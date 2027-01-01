import AppKit
import SwiftUI
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers

struct ProductionPlate: View {
    let part: PartEvaluation
    let spans: [StackAnalysis.Span]
    let summary: ProductionRun.Summary
    let unit: ProductionRun.Unit
    let target: SIMD2<Double>
    let hot: Bool
    let scale: Double

    private let mint = Color(red: 0.34, green: 0.91, blue: 0.78)
    private let amber = Color(red: 1, green: 0.69, blue: 0.35)
    private var histogram: some View {
        Canvas { c,size in
            let limits = summary.binLimitsMM
            let lo = min(target.x, limits.x), hi = max(target.y, limits.y)
            let h = size.height - 4, peak = Double(summary.bins.max() ?? 1)
            func x(_ v: Double) -> CGFloat { (v - lo) / (hi - lo) * size.width }
            let band = CGRect(x: x(target.x), y: 0, width: x(target.y)-x(target.x), height: h+3)
            c.fill(Path(band), with: .color(mint.opacity(0.09)))
            let dx = (limits.y - limits.x) / Double(summary.bins.count)
            let width = max(1, x(lo+dx) - 1)
            for (i,count) in summary.bins.enumerated() where count > 0 {
                let center = limits.x + dx * (Double(i)+0.5)
                let barHeight = max(2,h * Double(count)/peak)
                let bar = CGRect(x: x(center) - width/2, y: h - barHeight + 2, width: width, height: barHeight)
                c.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(center < target.x || center > target.y ? amber : mint))
            }
            for v in [target.x,target.y,unit.coldMM] {
                c.fill(Path(CGRect(x: x(v)-0.7, y: 0, width: 1.4, height: size.height)),
                       with: .color(.white.opacity(v == unit.coldMM ? 1 : 0.38)))
            }
        }.frame(height: 54)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment:.leading, spacing: 3) {
                    Text("PREDICTED YIELD").font(.caption.weight(.bold)).tracking(1.1)
                    Text(String(format:"%.3f%%",summary.yieldPercent)).font(.system(size: 29,weight:.semibold,design:.rounded)).foregroundStyle(mint)
                }
                Spacer()
                VStack(alignment:.trailing,spacing:4) {
                    Text("\(summary.passed) of \(summary.samples) in range").font(.headline)
                    Text(String(format:"95%% bound   %.3f – %.3f%%",summary.confidence95Percent.x,summary.confidence95Percent.y)).foregroundStyle(.secondary)
                }
            }
            histogram
            HStack {
                Text("Cold stack  ·  mm")
                Spacer()
                Text(String(format:"Limits   %+.4f … %+.4f",target.x,target.y))
            }.font(.caption).foregroundStyle(.secondary)
            ProductionReplay(part: part, spans: spans, deviationsMM: hot ? unit.hotDeviationsMM : unit.deviationsMM,
                             exaggeration: scale).frame(maxWidth:.infinity).aspectRatio(2.36,contentMode:.fit)
            HStack {
                Text("Unit \(unit.index)  ·  \(unit.outcome.label)").foregroundStyle(unit.outcome == .pass ? mint : amber)
                Spacer()
                Text(String(format: "%@   %+.5f mm",hot ? "At ΔT" : "Cold", hot ? unit.hotMM : unit.coldMM))
            }.font(.headline)
        }
        .monospacedDigit().padding(16).foregroundStyle(.white)
        .background(LinearGradient(colors:[Color(red:0.085,green:0.145,blue:0.205),Color(red:0.035,green:0.065,blue:0.105)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing))
        .environment(\.colorScheme,.dark)
    }
    @MainActor func png() throws -> Data {
        try renderPNG(width: 780,height: 540,error: "Could not render the production report.")
    }
}

struct ProductionWorkspace: View {
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    let edit: (StackAnalysis.Study) -> Void
    @State private var recipe: ProductionStudy
    @State private var source: String
    @State private var evidence: ProductionStudy.Evidence?
    @State private var job = 0
    @State private var busy = false
    @State private var error: String?
    @State private var selected = 0
    @State private var replay = 1
    @State private var hot = false
    @State private var scale = 100.0
    @State private var optionIndex = 0
    @State private var importing = false
    private var saved: [String:StackAnalysis.Study] { document.part.package.manifest.toleranceStudies ?? [:] }

    init(document: SceneDocument, initial: StackAnalysis.Study, close: @escaping () -> Void,
         edit: @escaping (StackAnalysis.Study) -> Void) {
        self.document = document; self.close = close; self.edit = edit
        let saved = document.part.package.manifest.toleranceStudies ?? [:]
        let first = saved["Matched spacers"] == nil ? saved.keys.sorted().first : "Matched spacers"
        let chain = initial.terms.isEmpty ? first.flatMap { saved[$0] } ?? initial : initial
        _source = State(initialValue: saved.keys.sorted().first(where: { saved[$0] == chain }) ?? "Current stack")
        _recipe = State(initialValue: ProductionStudy(chain))
    }

    private func clear() {
        busy = false; job += 1; evidence = nil; error = nil; optionIndex = 0; selected = 0
    }

    private func run(replaying: Int? = nil) {
        clear()
        selected = replaying ?? 0
        busy = true
    }

    private func evaluate() async {
        guard busy else { return }
        let ticket = job
        defer { if ticket == job { busy = false } }
        do {
            let data = try await recipe.evaluate(in: document, replay: selected == 0 ? nil : selected)
            guard ticket == job && !Task.isCancelled else { return }
            evidence = data
            selected = data.baseline.selected(selected).index
            replay = selected
        } catch {
            if ticket == job { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var controls: some View {
        Section("Assembly") {
            Menu {
                ForEach(saved.keys.sorted(),id: \.self) { name in
                    Button(name) { if let stack = saved[name] { source = name; recipe = ProductionStudy(stack) } }
                }
            } label: { Text(source) }.disabled(saved.isEmpty)
            Button("Edit face pairs in Stack…") { edit(recipe.chain) }
            if !recipe.chain.terms.isEmpty {
                DecimalTextField(title: "Minimum (mm)", value: $recipe.chain.targetMM.x)
                DecimalTextField(title: "Maximum (mm)", value: $recipe.chain.targetMM.y)
                TextField("Builds", value: $recipe.chain.samples, format: .number)
                TextField("Seed", value: $recipe.chain.seed, format: .number.grouping(.never))
            }
        }
        Section("Confidence") {
            DecimalTextField(title: "Target yield (%)",value: $recipe.settings.targetYield)
            DecimalTextField(title: "Precision (pp)", value: $recipe.settings.precisionPP)
            Text("Use 0 for a fixed lot or stop when the 95% interval half-width reaches this many percentage points.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Variation") {
            ProductionMeasurementsView(measurements: $recipe.measurements)
                .onChange(of: recipe.measurements) {
                    for i in recipe.settings.processes.indices {
                        guard let name = recipe.settings.processes[i].column else { continue }
                        recipe.settings.processes[i].column = recipe.measurements.flatMap { table in
                            (try? table.columnIndex(name)).map { table.columns[$0] }
                        }
                    }
                }
            DecimalTextField(title: "Change (°C)", value: $recipe.settings.temperatureChangeC)
            ForEach(recipe.chain.terms.indices,id: \.self) { i in
                process(i,recipe.chain.terms[i])
            }
        }
        Section("Movement") { ProductionMotionEditor(part: document.part, motion: $recipe.motion) }
        Section("Alternatives") {
            Toggle("Optimize tolerances", isOn: $recipe.settings.optimize)
            if recipe.settings.optimize {
                DecimalTextField(title: "Max shift (mm)",value: $recipe.settings.shiftLimitMM)
                Text("Allow one nominal adjustment. A higher weight makes tightening more expensive. Measured terms stay fixed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func process(_ index: Int, _ term: StackAnalysis.Term) -> some View {
        let config = Binding<ProductionRun.Process>(get: {
            recipe.settings.processes.indices.contains(index) ? recipe.settings.processes[index] : .init()
        }, set: { value in
            if recipe.settings.processes.indices.contains(index) { recipe.settings.processes[index] = value }
        })
        let p = config.wrappedValue
        let name = document.bodyDisplayNames.label(for: term.body)
        return DisclosureGroup("\(index+1)  " + name) {
            if let measures = recipe.measurements {
                Picker("Readings", selection: Binding(get: { p.column }, set: { value in
                    config.column.wrappedValue = value
                    if value != nil { config.triangular.wrappedValue = false }
                })) {
                    Text("Synthetic").tag(String?.none)
                    ForEach(measures.columns,id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            if p.column == nil {
                Toggle("Triangular variation", isOn: Binding(get: { p.triangular == true }, set: { config.triangular.wrappedValue = $0 }))
                if p.triangular != true {
                    Text((term.distribution ?? recipe.chain.distribution) == .normal ? "Normal ±3σ" : "Uniform").font(.caption)
                }
                Toggle("Lock dimension",isOn: Binding(get: { p.locked == true },set:{ config.locked.wrappedValue = $0 }))
                DecimalTextField(title: "Cost weight",value: Binding(get: { p.weight ?? 1 },set:{ config.weight.wrappedValue = $0 }))
            }
            DecimalTextField(title: "Expansion (ppm/°C)",value: Binding(get: { p.ppmPerC ?? 0 },set:{ config.ppmPerC.wrappedValue = $0 }))
        }
    }

    private func pill(_ text: String, good: Bool) -> some View {
        Text(text).font(.callout.bold()).foregroundStyle(good ? Color.mint : Color.orange)
            .padding(.horizontal,9).padding(.vertical,5)
            .background((good ? Color.mint : Color.orange).opacity(0.11), in: Capsule())
    }

    @ViewBuilder private func alternatives(_ report: ProductionStudy.Evidence) -> some View {
        if report.options.isEmpty {
            if recipe.settings.optimize { Text("No adjustable dimensions. Unlock a synthetic dimension to compare alternatives.") }
        } else {
            Picker("Compare", selection: $optionIndex) {
                Text("Original").tag(0)
                ForEach(report.options.indices,id:\.self) { i in
                    Text("Plan \(i+1)").tag(i+1)
                }
            }.pickerStyle(.segmented)
            if optionIndex > 0 && optionIndex <= report.options.count {
                let plan = report.options[optionIndex-1]
                HStack {
                    Text(String(format:"Relative precision cost   %.2f×",plan.relativeCost)).font(.headline)
                    Spacer()
                    Text("Validation seed \(String(plan.validationSeed))").foregroundStyle(.secondary)
                }
                ForEach(plan.proposedTerms.indices,id:\.self) { i in
                    let d = plan.proposedTerms[i].deviationsMM
                    if plan.change.scale[i] != 1 || plan.change.shiftMM[i] != 0 {
                        Text(report.spans[i].name + String(format:"   %+.5f / %+.5f mm    ·    Shift %+.5f mm",d.x,d.y,plan.change.shiftMM[i]))
                    }
                }
                Button("Review proposed tolerances in Stack…") {
                    var chain = recipe.chain
                    chain.terms = plan.proposedTerms
                    edit(chain)
                }.disabled(plan.change.shiftMM.contains { $0 != 0 })
                if plan.change.shiftMM.contains(where: { $0 != 0 }) {
                    Text("Edit the nominal dimension on the model before adopting this plan.").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func results(_ report: ProductionStudy.Evidence) -> some View {
        let proposal = report.options.indices.contains(optionIndex-1) ? report.options[optionIndex-1] : nil
        let summary = proposal?.validation ?? report.baseline
        let unit = summary.selected(selected)
        let plate = ProductionPlate(part: document.part, spans: report.spans, summary: summary, unit: unit,
                                    target: recipe.chain.targetMM, hot: hot, scale: scale)
        VStack(alignment: .leading, spacing: 12) {
            alternatives(report)
            HStack {
                let good = summary.meets(recipe.settings.targetYield)
                pill(good ? "Yield target supported" : "Yield target unconfirmed", good: good)
                pill(summary.worstCasePass ? "Worst case passes" : "Worst case fails",good: summary.worstCasePass)
                Spacer()
                Button("Export PNG…") {
                    error = StudySheet.saveFile(name:"Production.png",types:[.png]) { try plate.png().write(to: $0,options:.atomic) }
                }
            }
            plate.clipShape(RoundedRectangle(cornerRadius:14))
            if let reached = summary.precisionReached {
                Text(reached ? "Requested precision reached" : "Sample limit reached before requested precision").foregroundStyle(.secondary)
            }
            ForEach(ProductionRun.Outcome.allCases,id:\.rawValue) { outcome in
                if let example = summary.examples.first(where: { $0.outcome == outcome }) {
                    Button {
                        selected = example.index; replay = selected
                    } label: {
                        HStack {
                            Image(systemName: unit.outcome == outcome ? "scope" : "circle")
                            Text(outcome.label)
                            Spacer()
                            Text("\(summary.counts[outcome.rawValue] ?? 0) builds")
                            Image(systemName: "chevron.right")
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            HStack {
                if proposal == nil {
                    TextField("Unit", value: $replay,format: .number.grouping(.never)).frame(maxWidth: 110)
                    Button("Replay") { run(replaying: replay) }
                }
                Spacer()
                Toggle("At ΔT", isOn: $hot)
                Picker("Scale",selection:$scale) {
                    ForEach([1.0,10,50,100,250,500,1000],id:\.self) { Text("\(Int($0))×").tag($0) }
                }.frame(width:136)
            }
            Text(String(format:"Cold %+.5f mm   ·   At ΔT %+.5f mm",unit.coldMM,unit.hotMM))
            if let gap = unit.minimumGapMM { Text(String(format:"Smallest modeled gap   %.5f mm",gap)) }
            if let force = unit.peakPreloadN { Text(String(format:"Peak linear preload   %.2f N",force)) }
            if let row = unit.row { Text("Paired reading \(row) of \(report.rowCount)") }
            if let motion = report.motion { ProductionMotionResult(envelope: motion, modeledMinimumGapMM: unit.minimumGapMM) }
            DisclosureGroup("Study assumptions") {
                ForEach(report.assumptions,id:\.self) { Text($0).frame(maxWidth:.infinity, alignment:.leading) }
            }.font(.callout).foregroundStyle(.secondary)
        }.monospacedDigit()
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                Form { controls }.formStyle(.grouped).frame(width: 340)
                Divider()
                Group {
                    if busy {
                        ProgressView("Measuring faces and simulating production…")
                    } else if let evidence {
                        ScrollView { results(evidence).padding() }
                    } else {
                        VStack(spacing:14) {
                            Image(systemName:"chart.bar.xaxis").font(.system(size:44)).foregroundStyle(.teal)
                            Text("Virtual Production").font(.title.bold())
                            Text(recipe.chain.terms.isEmpty ? "Choose two or more signed face pairs in Stack. Save the chain to reuse it here." :
                                 "Build a virtual batch from \(recipe.chain.terms.count) measured dimensions. Inspect a failed unit, compare temperature changes and test new tolerances.")
                                .multilineTextAlignment(.center).frame(maxWidth:390)
                            if recipe.chain.terms.isEmpty {
                                Button("Choose face pairs…") { edit(recipe.chain) }
                            } else {
                                ForEach(recipe.chain.terms.indices.prefix(5),id:\.self) { i in
                                    let term = recipe.chain.terms[i]
                                    Text((term.direction == .add ? "+ " : "− ") + document.bodyDisplayNames.label(for:term.body) +
                                         String(format:"   %+.4f / %+.4f mm",term.deviationsMM.x,term.deviationsMM.y))
                                }
                                if recipe.chain.terms.count > 5 { Text("And \(recipe.chain.terms.count - 5) more dimensions") }
                            }
                        }.padding()
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled).padding(6) }
            Divider()
            HStack {
                Button("Done",action:close).keyboardShortcut(.cancelAction)
                Button("Import recipe…") { importing = true }
                Button("Export recipe…") {
                    error = StudySheet.saveFile(name:"Production.json",types:[.json]) { url in
                        try JSONEncoder().encode(recipe).write(to:url,options:.atomic)
                    }
                }.disabled(evidence == nil)
                Spacer()
                if busy { Button("Cancel") { clear() } }
                Button("Run production") { run() }.keyboardShortcut(.defaultAction).disabled(busy || recipe.chain.terms.count < 2)
            }.padding()
        }
        .onChange(of: recipe) { clear() }
        .onChange(of: optionIndex) { selected = 0 }
        .onChange(of: document.part.evaluationID) { clear() }
        .task(id: job) { await evaluate() }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom:url)
                defer { try? handle.close() }
                guard let data = try handle.read(upToCount: 4194305), data.count <= 4194304 else { throw MCPFailure("Use a recipe up to 4 MiB.") }
                let decoded = try JSONDecoder().decode(ProductionStudy.self, from:data)
                try decoded.chain.validate()
                guard decoded.chain.terms.count == decoded.settings.processes.count,
                      decoded.motion.map({ $0.bodyIDs.count == 2 }) ?? true else { throw MCPFailure("Check the recipe dimensions and motion.") }
                source = url.deletingPathExtension().lastPathComponent
                recipe = decoded
                clear()
            } catch { self.error = error.localizedDescription }
        }
    }
}
