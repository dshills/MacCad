import AppKit
import SwiftUI
import MacCadCore
import MacCadSketch
import simd

/// A bounded design-of-experiments search. Mass uses the solid's actual volume,
/// while the displacement and stress limits apply to every individual load case.
enum LoadOptimization {
    enum Alloy: String, Codable, CaseIterable {
        case aluminum, steel, titanium
        var material: StructuralStudy.Material {
            switch self {
            case .aluminum: .aluminum
            case .steel: .steel
            case .titanium: .titanium
            }
        }
        var density: Double {
            switch self {
            case .aluminum: 2700
            case .steel: 7850
            case .titanium: 4430
            }
        }
    }

    struct Driver: Codable, Equatable {
        var name: String
        var low, high: Double
        var steps: Int
    }

    struct Settings: Equatable {
        var body: CADID
        var drivers: [Driver]
        var loads: [SIMD3<Double>] = [[0,0,-500]]
        var axis = 0
        var fixedMax = false
        var alloy = Alloy.aluminum
        var divisions = 16
        var maxDeflection = 0.5
        var minFactor = 2.0
        var massWeight = 0.8

        func grid() throws -> [[Double]] {
            guard (1...2).contains(drivers.count), Set(drivers.map(\.name)).count == drivers.count,
                  drivers.allSatisfy({ (2...9).contains($0.steps) && $0.low < $0.high && ($0.high - $0.low).isFinite }) else {
                throw MCPFailure("Choose one or two distinct length parameters with increasing bounds and 2–9 steps each.")
            }
            guard (0...2).contains(axis), (6...28).contains(divisions), (1...4).contains(loads.count),
                  loads.allSatisfy({ (1e-6...1e9).contains(simd_length($0)) }),
                  (0...1).contains(massWeight), (1e-9...1e8).contains(maxDeflection),
                  (0.001...1e8).contains(minFactor) else {
                throw MCPFailure("Check the load direction, nonzero forces, analysis limits, grid density and mass weight.")
            }
            var rows: [[Double]] = [[]]
            for driver in drivers {
                let values = (0..<driver.steps).map { index in
                    index == driver.steps - 1 ? driver.high :
                        driver.low + (driver.high - driver.low) * Double(index) / Double(driver.steps - 1)
                }
                guard Set(values).count == values.count else { throw MCPFailure("Increase the parameter range.") }
                rows = rows.flatMap { prefix in values.map { prefix + [$0] } }
            }
            return rows
        }
    }

    struct Case: Codable {
        let stressMPa, displacementMM, safetyFactor, gridVolumeError: Double
    }
    struct Reading: Codable {
        let massG: Double
        let cases: [Case]
        var factor: Double { cases.map(\.safetyFactor).min() ?? 0 }
        var displacement: Double { cases.map(\.displacementMM).max() ?? .infinity }
        func satisfies(_ s: Settings) -> Bool { factor >= s.minFactor && displacement <= s.maxDeflection }
    }
    struct Row: Codable, Identifiable {
        let id: Int
        let dimensions: [Double]
        var reading: Reading?
        var problem: String?
        var score: Double?
        var pareto = false
    }

    // Normalize to the unmodified model, keeping costs comparable between searches.
    static func rank(_ rows: [Row], against base: Reading, settings s: Settings) -> [Row] {
        var ranked = rows
        let feasible = rows.compactMap { row -> Reading? in
            guard let r = row.reading, r.satisfies(s) else { return nil }
            return r
        }
        for i in ranked.indices {
            guard let r = ranked[i].reading else { continue }
            guard r.satisfies(s) else {
                var failed = [String]()
                if r.factor < s.minFactor { failed.append("Yield factor below limit") }
                if r.displacement > s.maxDeflection { failed.append("Deflection above limit") }
                ranked[i].problem = failed.joined(separator: " · ")
                continue
            }
            ranked[i].score = s.massWeight * r.massG / base.massG + (1-s.massWeight) * r.displacement / base.displacement
            ranked[i].pareto = !feasible.contains {
                $0.massG <= r.massG && $0.displacement <= r.displacement &&
                ($0.massG < r.massG || $0.displacement < r.displacement)
            }
        }
        return ranked.sorted {
            ($0.score ?? .infinity, !$0.pareto ? 1 : 0, $0.id) < ($1.score ?? .infinity, !$1.pareto ? 1 : 0, $1.id)
        }
    }

    static func analyze(_ part: PartEvaluation, _ s: Settings) async throws -> Reading {
        guard part.featureRebuildIssue == nil, let version = part.active[s.body],
              let scene = part.assembledBody(version)?.scene else {
            throw MCPFailure("The complete model and selected body must rebuild at this size.")
        }
        return try await MacCadMCP.runDetached {
            let solutions = try StructuralStudy.solveCases(scene, axis: s.axis, fixedMax: s.fixedMax, loads: s.loads,
                                                           material: s.alloy.material, divisions: s.divisions)
            let cases = solutions.map { Case(stressMPa: $0.maxStressMPa, displacementMM: $0.maxDisplacementMM,
                                             safetyFactor: $0.minSafetyFactor, gridVolumeError: $0.volumeError) }
            let result = Reading(massG: scene.properties.volume * s.alloy.density / 1e6, cases: cases)
            guard result.massG > 0, result.displacement > 0, result.massG.isFinite,
                  result.displacement.isFinite, result.factor.isFinite else { throw MCPFailure("Invalid load solution.") }
            return result
        }
    }

    @MainActor struct Report {
        let evaluation: UUID
        let revision: UInt64
        let settings: Settings
        let baseline: Reading
        let rows: [Row]
        var best: Row? { rows.first { $0.score != nil } }

        func preview(_ id: Int, in doc: SceneDocument) throws -> UUID {
            guard doc.part.evaluationID == evaluation, doc.part.package.manifest.revision == revision,
                  let choice = rows.first(where: { $0.id == id && $0.score != nil }) else {
                throw MCPFailure("Choose a feasible row from a search on the current model.")
            }
            let current = doc.part.package.manifest
            let adjusted = try settings.adjust(current, choice.dimensions)
            guard adjusted != current else { throw MCPFailure("This row is already applied.") }
            let definitions = try JSONSerialization.jsonObject(with: JSONEncoder().encode(adjusted.parameters))
            let plan = try MacCadModelingPlan(label:"Load optimization", objects:[
                ["command":"maccad_set_parameters", "arguments":["parameters":definitions]]
            ])
            try doc.beginModelingPlan(plan, revision:current.revision) { history, progress in
                var package = history.current.package
                package.manifest = adjusted
                let candidate = try await history.prepareParameterEdit(package)
                try history.acceptModelingPlanStep(candidate)
                let reading = try await analyze(history.current, settings)
                guard reading.satisfies(settings) else { throw MCPFailure("Rebuilt candidate missed a load limit.") }
                progress(1)
                return [["massG":reading.massG, "worstDeflectionMM":reading.displacement, "minSafetyFactor":reading.factor]]
            }
            guard let token = doc.modelingPlan?.id else { throw MCPFailure("Could not start the design preview.") }
            return token
        }
    }

    @MainActor static func search(_ s: Settings, in doc: SceneDocument, progress: (Int,Int)->Void = {_,_ in}) async throws -> Report {
        let grid = try s.grid()
        let original = doc.part
        let m = original.package.manifest
        guard s.drivers.allSatisfy({ driver in
            (m.parameters ?? []).contains { $0.name == driver.name && $0.kind == .length }
        }) else { throw MCPFailure("Use named length parameters on this model.") }
        func check() throws {
            try Task.checkCancellation()
            guard doc.part.evaluationID == original.evaluationID, doc.part.package.manifest.revision == m.revision,
                  doc.canStartFeature, !doc.saving else {
                throw MCPFailure("The model changed during the study. Run it again.")
            }
        }
        try check()
        let base = try await analyze(original,s)
        var rows: [Row] = []
        for (i,values) in grid.enumerated() {
            try check()
            var row = Row(id:i, dimensions:values)
            do {
                let proposed = try s.adjust(m,values)
                let part = proposed == m ? original : try await doc.prepareParameterCandidate(proposed).result
                row.reading = proposed == m ? base : try await analyze(part,s)
            } catch is CancellationError { throw CancellationError() }
            catch { row.problem = error.localizedDescription }
            rows.append(row)
            progress(i+1,grid.count)
        }
        try check()
        return Report(evaluation:original.evaluationID, revision:m.revision, settings:s, baseline:base,
                      rows:rank(rows,against:base,settings:s))
    }
}

extension LoadOptimization.Settings {
    @MainActor func adjust(_ m: PartManifest, _ values: [Double]) throws -> PartManifest {
        try DesignStudy.adjusted(m, axes:drivers.map { .init(name:$0.name,values:[]) }, values:values)
    }
}

extension MacCadMCP {
    static let optimizeLoadsTool: Tool = {
        let driver = modelingObject(["name": string, "low": number, "high": number, "steps": integer],
                                    requiring: ["name", "low", "high", "steps"])
        return tool("optimize_loads", "Evaluate a grid of length parameters against 1–4 end loads (N) on one clamped solid. Rank feasible mass/deflection tradeoffs. Set image to include a comparison PNG. Optional previewIndex rechecks a row in a standard modeling plan. Use plan_status before apply_plan. Linear elastic estimates only.",
                    ["revision": integer, "body": string, "drivers": array(driver, min: 1, max: 2),
                     "loadsN": array(array(number, min: 3, max: 3), min: 1, max: 4),
                     "axis": choice(["x", "y", "z"]), "fixed": choice(["min", "max"]),
                     "material": choice(LoadOptimization.Alloy.self), "divisions": integer,
                     "maxDeflectionMM": number, "minSafetyFactor": number, "massWeight": range(0...1),
                     "image": boolean, "previewIndex": integer], requiring: ["revision", "body", "drivers", "loadsN"])
    }()

    func optimizeLoads(_ args: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        try requireRevision(args,in:doc)
        var s = LoadOptimization.Settings(body:try args.required("body"),drivers:try args.required("drivers"))
        s.loads = try args.required("loadsN")
        let axis: String = try args.optional("axis") ?? "x"
        guard let index = ["x","y","z"].firstIndex(of:axis) else { throw MCPFailure("Use x, y or z.") }
        s.axis = index
        let fixed: String = try args.optional("fixed") ?? "min"
        guard fixed == "min" || fixed == "max" else { throw MCPFailure("Clamp min or max.") }
        s.fixedMax = fixed == "max"
        s.alloy = try args.optional("material") ?? .aluminum
        s.divisions = try args.optional("divisions") ?? s.divisions
        s.maxDeflection = try args.optional("maxDeflectionMM") ?? s.maxDeflection
        s.minFactor = try args.optional("minSafetyFactor") ?? s.minFactor
        s.massWeight = try args.optional("massWeight") ?? s.massWeight
        let report = try await LoadOptimization.search(s,in:doc)
        var output: Object = ["revision":doc.part.package.manifest.revision, "drivers":s.drivers.map(\.name),
                              "densityKgM3":s.alloy.density,"baseline":try json(report.baseline),
                              "rows":try json(report.rows),"feasible":report.rows.filter { $0.score != nil }.count,
                              "loadsN":try json(s.loads),"analysis":"Linear elastic estimates on discretized geometry. Verify convergence."]
        if let best = report.best { output["bestIndex"] = best.id }
        let selected: Int? = try args.optional("previewIndex")
        if try args.optional("image") ?? false {
            let name = doc.bodyDisplayNames.label(for:s.body)
            pngs.append(try LoadComparison(report:report, selection:selected ?? report.best?.id, name:name).png())
        }
        if let id = selected {
            output["planId"] = try report.preview(id,in:doc).uuidString.lowercased()
        }
        return output
    }
}

extension SceneDocument {
    var canOptimizeLoads: Bool {
        canStartFeature && !part.active.isEmpty && part.package.manifest.parameters?.contains { $0.kind == .length } == true
    }

    func openLoadOptimization() {
        guard canOptimizeLoads, let window = NSApp.mainWindow, window.attachedSheet == nil,
              let selected = selectedBody ?? part.bodies.first?.id else { return }
        let manifest = part.package.manifest
        guard let values = try? manifest.parameterValues() else {
            report(MCPFailure("Resolve the parameter formulas before starting a load study."))
            return
        }
        let names = (manifest.parameters ?? []).filter { $0.kind == .length }.map(\.name)
        let drivers = names.compactMap { name -> LoadOptimization.Driver? in
            guard let initial = values[name]?.value else { return nil }
            let span = max(1,abs(initial)/4)
            return .init(name:name,low:initial-span,high:initial+span,steps:5)
        }
        guard let first = drivers.first else { return }
        window.presentModalPanel(title: "Optimize Under Load", size: NSSize(width: 960, height: 625),
                                 minSize: NSSize(width: 840, height: 530)) { close in
            LoadDesignView(document: self, available: drivers, settings: .init(body: selected, drivers: [first]), close: close)
        }
    }
}

private struct LoadDesignView: View {
    @ObservedObject var document: SceneDocument
    let available: [LoadOptimization.Driver]
    @State var settings: LoadOptimization.Settings
    let close: () -> Void
    @State private var job: Task<Void,Never>?
    @State private var progress = 0.0
    @State private var report: LoadOptimization.Report?
    @State private var error: String?
    @State private var selection: Int?

    private func clear() { report = nil; selection = nil; error = nil }
    private func run() {
        clear(); progress = 0
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let result = try await LoadOptimization.search(settings, in: document) { progress = Double($0) / Double($1) }
                try Task.checkCancellation()
                report = result; selection = result.best?.id
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }

    private var driverSettings: some View {
        Section("Length parameters · mm") {
            ForEach(settings.drivers.indices, id: \.self) { i in
                if let driver = $settings.drivers.safeItem(i) {
                    Picker("Driver \(i + 1)", selection: .map(driver, get: { $0.name }, set: { value, name in
                        if let match = available.first(where: { $0.name == name }) { value = match }
                    })) {
                        ForEach(available, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    HStack { DecimalTextField(title: "Min", value: driver.low); DecimalTextField(title: "Max", value: driver.high) }
                    Stepper("\(driver.wrappedValue.steps) sizes", value: driver.steps, in: 2...9)
                }
            }
            if settings.drivers.count == 2 {
                Button("Remove second driver") { settings.drivers.removeLast() }
            } else if let other = available.first(where: { $0.name != settings.drivers.first?.name }) {
                Button("Add second driver") { settings.drivers.append(other) }
            }
        }
    }

    private var controls: some View {
        Form {
            Section("Clamped solid") {
                StudyBodyPicker(document: document, selection: $settings.body)
                CasePicker("Material", selection: $settings.alloy) { $0.rawValue.capitalized }
                AxisSegmentPicker(title: "Axis", selection: $settings.axis)
                Picker("Fixed end", selection: $settings.fixedMax) { Text("Min").tag(false); Text("Max").tag(true) }.pickerStyle(.segmented)
                Stepper("\(settings.divisions) grid divisions", value: $settings.divisions, in: 6...28)
            }
            driverSettings
            Section("End forces · N") {
                ForEach(settings.loads.indices, id: \.self) { i in
                    if let load = $settings.loads.safeItem(i) {
                        HStack {
                            DecimalTextField(title: "X", value: load.x)
                            DecimalTextField(title: "Y", value: load.y)
                            DecimalTextField(title: "Z", value: load.z)
                        }
                    }
                }
                HStack {
                    Button("Add case") { settings.loads.append([0, 250, 0]) }.disabled(settings.loads.count >= 4)
                    Button("Remove last") { settings.loads.removeLast() }.disabled(settings.loads.count == 1)
                }
            }
            Section("Limits across all cases") {
                DecimalTextField(title: "Max deflection · mm", value: $settings.maxDeflection)
                DecimalTextField(title: "Min yield factor", value: $settings.minFactor)
                Slider(value: $settings.massWeight, in: 0...1, step: 0.05)
                HStack { Text("Stiffness"); Spacer(); Text("Mass \(Int((100 * settings.massWeight).rounded()))%") }
            }
        }.formStyle(.grouped).frame(width: 335).disabled(job != nil)
    }

    private func results(_ r: LoadOptimization.Report) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mass and deflection").font(.title2.bold())
                Spacer()
                Button("Export PNG…") {
                    error = StudySheet.saveFile(name: "Load-comparison.png", types: [.png]) {
                        let name = document.bodyDisplayNames.label(for: r.settings.body)
                        try LoadComparison(report: r, selection: selection, name: name).png().write(to: $0, options: .atomic)
                    }
                }
            }
            Text(String(format:"Current   %.1f g    ·    %.4f mm    ·    %.2f× yield factor",r.baseline.massG,r.baseline.displacement,r.baseline.factor))
            Text("□ Current    ·    Mint Pareto frontier    ·    Blue feasible    ·    Orange outside limits")
                .font(.caption).foregroundStyle(.secondary)
            LoadChart(report:r,selection:selection).frame(height:165)
            HStack { Text("Size · mm"); Spacer();Text("Mass · g");Text("Defl. · mm");Text("Factor") }.font(.caption)
            List(r.rows,selection:$selection) { row in
                HStack {
                    Text(row.dimensions.map(StudySheet.number).joined(separator:" × "))
                    Spacer()
                    if let m = row.reading {
                        Text(String(format:"%.1f",m.massG)).frame(width:66,alignment:.trailing)
                        Text(String(format:"%.4f",m.displacement)).frame(width:77,alignment:.trailing)
                        Text(String(format:"%.2f",m.factor)).frame(width:55,alignment:.trailing)
                    }
                    if let problem = row.problem {
                        Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange).help(problem)
                    } else if row.pareto { Image(systemName:"diamond.fill").foregroundStyle(.mint) }
                }.monospacedDigit().tag(row.id)
            }
            if let reason = r.rows.first(where: { $0.id == selection })?.problem {
                Text(reason).font(.caption).foregroundStyle(.orange)
            } else if r.best == nil {
                Text("No size met both limits. Select a row to see why.").foregroundStyle(.orange)
            } else {
                Text("Best score first. Preview rechecks the selected row.").font(.caption)
            }
        }
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                controls
                Divider()
                VStack(alignment:.leading) {
                    if let r = report { results(r) }
                    else if job != nil {
                        ProgressView("Rebuilding and solving load cases",value:progress)
                    } else {
                        ContentUnavailableView("Find a lighter design",systemImage:"chart.dots.scatter",
                            description:Text("Choose a solid driven by a named length. Each candidate is rebuilt and loaded at the end opposite the clamp."))
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.caption) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity).padding()
            }
            Divider()
            HStack {
                Text("Linear elastic estimates · Check grid convergence before drawing conclusions.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { job?.cancel();close() }.keyboardShortcut(.cancelAction)
                if job != nil { Button("Stop") { job?.cancel() } }
                else { Button("Compare",action:run).buttonStyle(.borderedProminent) }
                Button("Preview") {
                    guard let report, let selection else { return }
                    do { _ = try report.preview(selection,in:document);close() }
                    catch { self.error = error.localizedDescription }
                }.disabled(report?.rows.first(where: { $0.id == selection })?.score == nil)
            }.padding(12)
        }
        .onChange(of: settings) { clear() }
        .onChange(of: document.part.evaluationID) { clear() }
        .onChange(of: document.part.package.manifest.revision) { clear() }
        .onDisappear { job?.cancel() }
    }
}

private struct LoadChart: View {
    let report: LoadOptimization.Report
    let selection: Int?
    var body: some View {
        Canvas { context, size in
            let points = report.rows.compactMap(\.reading) + [report.baseline]
            let mx = points.map(\.massG).max() ?? 1, my = points.map(\.displacement).max() ?? 1
            let rect = CGRect(x: 55, y: 25, width: max(1, size.width - 84), height: max(1, size.height - 55))
            func pt(_ r: LoadOptimization.Reading) -> CGPoint {
                CGPoint(x: rect.minX + rect.width * r.massG / mx, y: rect.maxY - rect.height * r.displacement / my)
            }
            for i in 0...4 {
                let y = rect.minY + rect.height * Double(i) / 4, x = rect.minX + rect.width * Double(i) / 4
                func tick(_ v: Double) -> Text { Text(String(format: "%.3g", v)).font(.caption.monospacedDigit()).foregroundColor(.secondary) }
                context.draw(tick(my * Double(4 - i) / 4), at: CGPoint(x: rect.minX - 9, y: y), anchor: .trailing)
                context.draw(tick(mx * Double(i) / 4), at: CGPoint(x: x, y: rect.maxY + 15))
                context.strokeLine(.init(x: rect.minX, y: y), .init(x: rect.maxX, y: y), color: .gray.opacity(0.23))
            }
            context.draw(Text("Deflection · mm").font(.caption), at: CGPoint(x: 17, y: 8), anchor: .leading)
            context.draw(Text("Mass · g").font(.caption), at: CGPoint(x: rect.maxX, y: 8), anchor: .trailing)
            let base = pt(report.baseline)
            context.stroke(Path(CGRect(x: base.x - 6, y: base.y - 6, width: 12, height: 12)), with: .color(.primary), lineWidth: 1.5)
            for row in report.rows.reversed() {
                guard let reading = row.reading else { continue }
                let p = pt(reading)
                let color: Color = row.pareto ? .mint : row.problem == nil ? .blue : .orange
                context.fill(.circle(center: p, radius: 4), with: .color(color))
                if selection == row.id { context.stroke(.circle(center: p, radius: 8), with: .color(.primary), lineWidth: 2) }
            }
        }.background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct LoadComparison: View {
    let report: LoadOptimization.Report
    let selection: Int?
    let name: String

    private func metrics(_ label:String, _ r: LoadOptimization.Reading) -> some View {
        HStack {
            Text(label).fontWeight(.medium).lineLimit(1)
            Spacer()
            Text(String(format:"%.1f g", r.massG)).frame(width:110,alignment:.trailing)
            Text(String(format:"%.4f mm", r.displacement)).frame(width:124,alignment:.trailing)
            Text(String(format:"%.2f× yield factor", r.factor)).frame(width:155,alignment:.trailing)
        }.font(.system(size:16).monospacedDigit())
    }

    var body: some View {
        let s = report.settings
        let row = report.rows.first { $0.id == selection }
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Text(name).font(.title.bold()).lineLimit(1)
                Spacer()
                Text("\(report.rows.filter { $0.score != nil }.count) of \(report.rows.count) feasible")
                    .font(.headline).foregroundStyle(.mint)
            }
            Text("\(s.alloy.rawValue.capitalized)   ·   \(s.loads.count) load cases   ·   \(s.divisions) divisions   ·   \(s.drivers.map(\.name).joined(separator:" × "))  (mm)")
                .foregroundStyle(.secondary).lineLimit(1)
            LoadChart(report:report,selection:selection)
            HStack(spacing:20) {
                Text("□  Current")
                Text("◯  Selection")
                Text("●  Pareto frontier").foregroundStyle(.mint)
                Text("●  Feasible").foregroundStyle(.blue)
                Text("●  Outside limits").foregroundStyle(.orange)
            }.font(.callout)
            Divider()
            metrics("Current",report.baseline)
            if let row, let reading = row.reading {
                metrics(row.dimensions.map(StudySheet.number).joined(separator:" × ")+" mm",reading)
                    .foregroundStyle(row.score == nil ? Color.orange : Color.mint)
            } else {
                Text(row?.problem ?? "No feasible candidate selected").lineLimit(1).foregroundStyle(.orange)
            }
            Text("MacCad   /   Linear elastic estimates   ·   Worst case per metric   ·   Check mesh convergence")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(28).frame(width:800,height:500)
        .background(Color(red:0.048,green:0.077,blue:0.117))
        .environment(\.colorScheme,.dark)
    }

    @MainActor func png() throws -> Data {
        try renderPNG(width: 800, height: 500, error: "Could not render the comparison.")
    }
}
