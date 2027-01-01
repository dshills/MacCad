import SwiftUI
import MacCadCore
import MacCadPersistence
import MacCadSketch
import UniformTypeIdentifiers

struct PrintReliabilitySheet: View {
    typealias Study = PrintReliability
    @ObservedObject var document: SceneDocument
    let snapshot: PrintReviewSnapshot
    let apply: (PrintStudio.Orientation) -> Void
    @Environment(\.dismiss) private var dismiss
    @CurrentWorkspaceStyle private var style
    @State private var settings: Study.Request
    @State private var direction: Study.Direction
    @State private var manual: Bool
    @State private var gap: Double
    @State private var demo = false
    @State private var replay = 1
    @State private var calibration = false
    @State private var current: Study.Report?
    @State private var warning: String?
    @State private var busy = false
    @State private var job = 0
    private struct Proposal: Identifiable {
        let id = UUID()
        let studio: ScriptStudio
    }
    @State private var staged: Proposal?
    private var plan: PrintStudio { snapshot.plan }
    private var profile: PrinterProfile { plan.report.printer }
    private var script: [String:Double] { document.part.package.manifest.scriptRecipe?.values ?? [:] }
    private var candidates: [Study.Candidate] { current?.candidates ?? [] }
    private var choice: Study.Candidate? { candidates.first { $0.orientation == direction } }

    init(document: SceneDocument, snapshot: PrintReviewSnapshot, focus: CADID?, apply: @escaping (Study.Direction)->Void) {
        self.document = document
        self.snapshot = snapshot
        self.apply = apply
        let report = snapshot.plan.report
        let parts = report.placements
        let axle = parts.first { $0.name == "Planet 1" }
        let carrier = parts.first { $0.name == "Carrier" }
        let first = focus ?? axle?.body ?? parts.first?.body
        let partner = first == axle?.body ? carrier?.body : nil
        let second = partner ?? parts.first { $0.body != first }?.body
        var q = Study.Request(bodies:[first,second].compactMap { $0 })
        let values = document.part.package.manifest.scriptRecipe?.values
        if partner != nil, let pin = values?["pin"] {
            q.context = "Scatto carrier"
            q.spanMM = pin
            q.minimumMM = 0.38
            q.parameter = "pin"
            q.control = .pin
        }
        _settings = State(initialValue:q)
        _manual = State(initialValue:second == nil || (partner == nil && parts.count > 2) || snapshot.calibration)
        _gap = State(initialValue:report.printer.clearance)
        _direction = State(initialValue:parts.first(where:{ $0.body == first })?.pose.orientation ?? .upright)
    }

    private var request: Study.Request {
        var q = settings
        q.nominalGapMM = manual ? gap : nil
        return q
    }

    private func invalidate() {
        job += 1
        busy = false
        current = nil
        warning = nil
    }

    private func run(_ index: Int? = nil) {
        invalidate()
        pendingIndex = index
        busy = true
    }
    @State private var pendingIndex: Int?

    private func evaluate() async {
        guard busy else { return }
        let key = job
        defer { if key == job { busy = false } }
        do {
            var input = request
            input.replay = pendingIndex
            let report = try await Study.run(input,review:snapshot,document:document,demonstration:demo)
            guard key == job && !Task.isCancelled else { return }
            current = report
            replay = choice?.lot?.selected.index ?? 1
        } catch {
            if key == job && !Task.isCancelled { warning = error.localizedDescription }
        }
    }

    private func chooseBody(_ index: Int) -> some View {
        let selected = Binding<CADID?>(get:{
            settings.bodies.indices.contains(index) ? settings.bodies[index] : nil
        },set:{ id in
            var ids = settings.bodies
            if let id {
                if index == ids.count { ids.append(id) }
                else if ids.indices.contains(index) { ids[index] = id }
            } else if ids.count == 2 { ids.removeLast(); manual = true }
            settings.bodies = ids
            settings.firstLayerSides = min(settings.firstLayerSides,ids.count)
            settings.parameter = nil
            settings.context = ""
        })
        return Picker(index == 0 ? "Opening" : "Mate",selection:selected) {
            if index == 1 { Text("External part").tag(nil as CADID?) }
            ForEach(plan.report.placements,id:\.body) { item in
                Text(item.name).tag(Optional(item.body))
            }
        }
    }

    private var controls: some View {
        Form {
            Section("Interface") {
                chooseBody(0)
                chooseBody(1)
                Picker("Fit",selection:$settings.kind) {
                    ForEach(Study.Kind.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
                }.onChange(of:settings.kind) { gap = settings.kind.startingGap(profile) }
                Toggle("Specify design gap",isOn:$manual).disabled(settings.bodies.count != 2)
                if manual { DecimalTextField(title:"Per side (mm)",value:$gap) }
                else { Text("Uses the closest solid separation. Specify a gap for a different interface.").font(.caption) }
                TextField("Trial label",text:$settings.context,prompt:Text("e.g. Drive pin"))
                Picker("Measure along",selection:$settings.axis) {
                    Text("X").tag(0); Text("Y").tag(1); Text("Z").tag(2)
                }.pickerStyle(.segmented)
                DecimalTextField(title:"Mate width (mm)",value:$settings.spanMM)
                Picker("Edges at first layer",selection:$settings.firstLayerSides) {
                    ForEach(0...settings.bodies.count,id:\.self) { Text(String($0)) }
                }
            }
            Section("Acceptable gap · mm per side") {
                DecimalTextField(title:"Minimum",value:$settings.minimumMM)
                DecimalTextField(title:"Maximum",value:$settings.maximumMM)
                DecimalTextField(title:"Target (%)",value:$settings.targetPercent)
                DecimalTextField(title:"Max change (mm)",value:$settings.limitMM)
                if !script.isEmpty {
                    Picker("Script input",selection:$settings.parameter) {
                        Text("Suggestion only").tag(String?.none)
                        ForEach(script.keys.sorted(),id:\.self) { Text($0).tag(Optional($0)) }
                    }
                    if settings.parameter != nil {
                        Picker("Adjust",selection:$settings.control) {
                            Text("Gap per side").tag(Study.Control.gap)
                            Text("Bore diameter").tag(Study.Control.bore)
                            Text("Pin diameter").tag(Study.Control.pin)
                        }
                    }
                }
            }
            Section("Simulation") {
                TextField("Prints",value:$settings.samples,format:.number)
                TextField("Seed",value:$settings.seed,format:.number.grouping(.never))
                Text("Use 1,000–100,000 draws. Choose one direction for both parts. Recheck the final plate after any orientation overrides.").font(.caption)
            }
        }.formStyle(.grouped).frame(width:315)
    }

    private func mm(_ x: Double) -> String { String(format:"%.3f",x) }

    private var ranking: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Compare orientations").font(.headline)
                Spacer()
                if let current {
                    Text(String(format:"Parts  %.1f–%.1f g",current.materialGrams.x,current.materialGrams.y)).foregroundStyle(.secondary)
                }
            }
            Grid(alignment:.trailing,horizontalSpacing:14,verticalSpacing:4) {
                GridRow {
                    Text("Direction").gridColumnAlignment(.leading)
                    Text("In range")
                    Text("Plates")
                    Text("Contact mm²")
                    Text("Overhang mm²")
                    Text("Support est.")
                }.foregroundStyle(.secondary)
                ForEach(candidates,id:\.orientation) { c in
                    GridRow {
                        Button { direction = c.orientation } label: {
                            HStack {
                                Image(systemName:direction == c.orientation ? "checkmark.circle.fill" : "circle.fill")
                                    .foregroundStyle(c.fits ? c.risk == .unknown ? Color.blue : c.signal : .red)
                                Text(c.orientation.label)
                            }.frame(minWidth:120,alignment:.leading)
                        }.buttonStyle(.plain)
                        Text(c.lot.map { String(format:"%.2f%%",$0.yieldPercent) } ?? (c.fits ? "Unmeasured" : "Too large"))
                        Text(String(c.plates))
                        Text(String(format:"%.1f",c.contactMM2))
                        Text(String(format:"%.1f",c.overhangMM2))
                        Text(String(format:"%.2f g",c.supportProxyGrams))
                    }.padding(.vertical,2).fontWeight(c.orientation == direction ? .bold : .regular)
                }
            }.font(.callout.monospacedDigit())
            Text("Support estimate uses projected area, half height and 15% fill. Check in your slicer.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary.opacity(0.33),in:RoundedRectangle(cornerRadius:12))
    }

    @ViewBuilder private func correction(_ c: Study.Candidate) -> some View {
        if let plan = c.correction {
            VStack(alignment:.leading,spacing:7) {
                HStack {
                    Label("Try a \(mm(plan.gapMM)) mm gap",systemImage:"arrow.left.and.right").font(.headline)
                    Spacer()
                    Text(String(format:"%.2f%% validated",plan.validation.yieldPercent)).bold()
                }
                Text(plan.meetsTarget ? "The new simulation supports your target." : "This improves the lot but falls short of the target.")
                if let values = plan.scriptValues, let key = settings.parameter, let value = values[key] {
                    HStack {
                        Text("\(key)   \(mm(script[key] ?? 0)) → \(mm(value)) mm")
                        Spacer()
                        Button("Review in Script Studio…") {
                            let studio = ScriptStudio(document:document)
                            studio.previewOnOpen = false
                            studio.values = values
                            if !studio.python.isEmpty {
                                studio.status = "Check the changed parameter, preview, apply and remeasure the printed fit."
                            }
                            staged = Proposal(studio:studio)
                        }.disabled(!document.canReviewDesign || document.workflowRecording != nil)
                    }
                }
            }.font(.callout).padding(12).background(Color.teal.opacity(0.1),in:RoundedRectangle(cornerRadius:12))
        } else if let lot = c.lot, lot.simulation95Percent.x < settings.targetPercent {
            Text("No validated improvement inside the adjustment limit. Try another orientation or revise the interface.").foregroundStyle(.secondary)
        }
    }


    private var results: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if let report = current, let c = choice {
                    ReliabilityCard(report:report,candidate:c).clipShape(RoundedRectangle(cornerRadius:14))
                    HStack {
                        Button("Save PNG…") {
                            warning = StudySheet.saveFile(name:"Print Fit.png", types:[.png]) { url in
                                try ReliabilityCard(report:report,candidate:c).png().write(to:url,options:.atomic)
                            }
                        }
                        Spacer()
                        if c.lot != nil {
                            TextField("Unit",value:$replay,format:.number.grouping(.never)).frame(width:80)
                            Button("Replay") { run(replay) }
                        }
                    }
                    if let solid = report.solidGapMM, manual {
                        Text("Closest solid distance \(mm(solid)) mm. The lot uses your specified interface gap.").font(.callout)
                    }
                    correction(c)
                    ranking
                    ForEach(report.assumptions,id:\.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                } else {
                    ZStack(alignment:.topLeading) {
                        if let item = plan.report.placements.first(where: { $0.body == settings.bodies.first }) {
                            PrintBedPreview(job:plan,page:item.plate,inspect:false,focus:item.body,top:false) { id in
                                if let id, settings.bodies.first != id {
                                    settings.bodies = [id] + Array(settings.bodies.filter { $0 != id }.prefix(1))
                                    settings.context = ""
                                    settings.parameter = nil
                                }
                            }.id(item.body)
                        }
                        VStack(alignment:.leading,spacing:3) {
                            Text("Print Reliability").font(.title2.bold())
                            Text("Double-click a solid to choose the opening.").foregroundStyle(.secondary)
                        }.padding(14).environment(\.colorScheme,.dark).foregroundStyle(.white)
                    }.frame(height:340).clipShape(RoundedRectangle(cornerRadius:14))
                    Text("Will these parts fit?").font(.title2.bold())
                    Text("Choose the two mating solids, or specify a gap for an external part. Set acceptable clearances per side, then compare all six print directions.")
                    Text("Start with the printer fingerprint if you have readings. Practice uses 24 synthetic coupons per direction without changing your measurements.").foregroundStyle(.secondary)
                    if busy { ProgressView("Comparing print directions…").controlSize(.small) }
                }
            }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
        }
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"printer.fill").font(.title2).foregroundStyle(.teal)
                VStack(alignment:.leading) {
                    Text("Print Reliability").font(.title2.bold())
                    Text("\(profile.name) · \(profile.material) · \(mm(profile.nozzle)) mm nozzle · \(mm(profile.layer)) mm layer")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Build direction",selection:$direction) {
                    ForEach(Study.directions,id:\.self) { Text($0.label).tag($0) }
                }.labelsHidden().fixedSize()
                Button("Printer fingerprint…",systemImage:"touchid") { calibration = true }
            }.padding(15)
            Divider()
            HStack(spacing:0) { controls; Divider(); results }
            Divider()
            if let warning { Text(warning).textSelection(.enabled).foregroundStyle(.red).padding(6) }
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Toggle("Practice · synthetic readings",isOn:$demo)
                    .toggleStyle(.checkbox).foregroundStyle(demo ? Color.orange : Color.secondary)
                Spacer()
                if let c = choice {
                    Button("Use direction in layout") { apply(c.orientation); dismiss() }
                        .disabled(!c.fits || snapshot.calibration)
                        .help("Use this direction for all parts. This resets individual overrides and replans the print.")
                }
                if busy { Button("Stop") { invalidate() } }
                Button("Run virtual prints") { run() }.keyboardShortcut(.defaultAction).disabled(busy)
            }.padding(14)
        }.frame(width:1020,height:722)
        .drawingWindowBackground(style)
        .onChange(of:request) { invalidate() }
        .onChange(of:demo) { invalidate() }
        .onChange(of:direction) { replay = choice?.lot?.selected.index ?? 1 }
        .onChange(of:document.part.evaluationID) { invalidate(); dismiss() }
        .task(id:job) { await evaluate() }
        .sheet(isPresented:$calibration) {
            PrinterFingerprintSheet(profile:profile,direction:direction,kind:settings.kind.rawValue,context:settings.context,
                                    nominalGapMM:current?.nominalGapMM ?? request.nominalGapMM) {
                demo = false
                invalidate()
            }
        }
        .sheet(item:$staged) { action in
            ScriptStudioSheet(document:document,close:{ staged = nil },studio:action.studio)
        }
    }
}
