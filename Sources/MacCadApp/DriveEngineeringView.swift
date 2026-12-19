import SwiftUI
import MacCadCore

private typealias Engine = DriveEngineering

private func driveNumber(_ value: Double) -> String {
    String(format: "%.5g", locale: Locale(identifier: "en_US_POSIX"), value)
}

struct DriveResponseChart: View {
    let report: DriveEngineering.Report
    let study: DriveEngineering.Study

    @MainActor static func png(_ report: DriveEngineering.Report, study: DriveEngineering.Study) throws -> Data {
        try DriveResponseChart(report: report, study: study)
            .renderPNG(width: 720, height: 270, error: "Could not render the shaft response.")
    }

    var body: some View {
        Canvas { context, size in
            let width = size.width, height = size.height
            let minX = report.trace.first?.xMM ?? 0, maxX = report.trace.last?.xMM ?? study.inputs.spanMM
            let span = maxX - minX, margin = 38.0
            let base = height * 0.47, shaft = height * 0.27
            let mint = Color(red:0.38,green:0.95,blue:0.8), copper = Color(red:1,green:0.68,blue:0.32)
            let ice = Color(red:0.48,green:0.80,blue:1), secondary = Color(red:0.68,green:0.78,blue:0.89)
            func x(_ station: Double) -> Double { margin + (width - margin*2)*(station - minX)/span }
            func text(_ value: String, _ x: Double, _ y: Double, _ color: Color, _ anchor: UnitPoint = .center) {
                context.draw(Text(value).font(.system(size: width < 530 ? 10 : 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(color), at: CGPoint(x: x, y: y), anchor: anchor)
            }
            text("OUTPUT SHAFT   /   mm", 15, 17, secondary, .leading)
            text("\(report.result.bearing)   ·   Ø\(driveNumber(report.result.shaftMM))", width - 15, 17, .white, .trailing)
            let rail = CGRect(x: margin, y: shaft - 7, width: width - 2 * margin, height: 14)
            context.fill(Path(roundedRect: rail, cornerRadius: 3),
                         with: .linearGradient(Gradient(colors: [.gray, .white, .gray, .black]),
                                               startPoint: .init(x: 0, y: shaft - 7), endPoint: .init(x: 0, y: shaft + 8)))
            for (station, name, color) in [(study.inputs.gearMM, "Drive", copper), (study.inputs.couplingMM, "Load", mint),
                                           (0.0, "A", ice), (study.inputs.spanMM, "B", ice)] {
                let pos = x(station), box = CGRect(x: pos - 7, y: shaft - 13, width: 14, height: 26)
                context.strokeLine(.init(x: pos, y: shaft - 10), .init(x: pos, y: height - 38), color: color.opacity(0.32))
                context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(color.opacity(0.78)))
                context.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(color))
                text(name, pos, (name == "A" || name == "B") ? shaft + 24 : shaft - 24, color)
            }
            for i in 0...3 {
                let y = base + Double(i) / 3 * (height - 44 - base)
                context.strokeLine(.init(x: margin, y: y), .init(x: width - margin, y: y), color: .white.opacity(i == 0 ? 0.4 : 0.12))
            }
            let scale = max(report.result.peakDeflectionMM, 1e-15)
            var path = Path.polyline(report.trace.map { CGPoint(x: x($0.xMM), y: base + (height - 48 - base) * $0.deflectionMM / scale) })
            context.stroke(path, with: .color(ice), lineWidth: 2.5)
            path.addLine(to: .init(x: x(maxX), y: base)); path.addLine(to: .init(x: x(minX), y: base)); path.closeSubpath()
            context.fill(path, with: .linearGradient(Gradient(colors: [ice.opacity(0.02), ice.opacity(0.35)]),
                                                     startPoint: .init(x: 0, y: base), endPoint: .init(x: 0, y: height - 40)))
            text("DEFLECTION · SCALED", 15, height-18, ice, .leading)
            text("\(driveNumber(report.result.peakDeflectionMM * 1000)) µm at \(driveNumber(report.result.peakStationMM)) mm",
                 width-15, height-18, .white, .trailing)
        }
        .background(LinearGradient(colors:[Color(red:0.1,green:0.17,blue:0.25), Color(red:0.035,green:0.067,blue:0.114)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing))
        .accessibilityLabel("Output shaft deflection. Peak \(driveNumber(report.result.peakDeflectionMM*1000)) micrometers at \(driveNumber(report.result.peakStationMM)) millimeters.")
    }
}

struct DriveEngineeringView: View {
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    @CurrentWorkspaceStyle private var style
    @State private var indexing = false
    @State private var setup = IndexInputs()
    @State private var study = Engine.Study()
    @State private var editor = "Drive"
    @State private var objective = Engine.Objective.balanced
    @State private var bores = "0, 10, 14, 18"
    @State private var preloads = "250, 750, 1000"
    @State private var searchStock = true
    @State private var searchMetals = true
    @State private var comparison: Engine.Comparison?
    @State private var failure: String?

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"gearshape.2.fill").foregroundStyle(style.linear).font(.title)
                VStack(alignment:.leading, spacing:2) {
                    Text("Drive Engineering").font(.title2.bold())
                    Text(indexing ? "Universal dividing head" : "Independent study · Starts with Nautilus dimensions").font(.callout).foregroundStyle(style.secondary)
                }
                Spacer()
                Picker("Study", selection: $indexing) {
                    Text("Drive & Shaft").tag(false)
                    Text("Dividing Head").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if indexing {
                    Button("Reset") { setup = .init() }
                } else {
                    Button("Reset to Nautilus") { study = .init(); resetSearch() }
                }
                Button("Done",action:close).keyboardShortcut(.defaultAction)
            }.padding(16)
            Divider()
            if indexing { IndexWorkshop(setup: $setup) }
            else { driveWorkbench }
        }.drawingWindowBackground(style)
    }

    private var driveWorkbench: some View {
        Group {
            HStack(spacing:0) {
                VStack(spacing:12) {
                    Picker("Inputs",selection:$editor) {
                        ForEach(["Drive","Shaft","Limits","Search"],id:\.self) { Text($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            switch editor {
                            case "Drive": driveInputs
                            case "Shaft": shaftInputs
                            case "Limits":
                                Text("Acceptance limits").font(.headline)
                                ForEach(Engine.limitFields,id:\.key) { field in
                                    numeric(field.title, $study.limits[dynamicMember:field.path])
                                }
                                Text("A zero retained preload limit allows one bearing to unload. Set a positive minimum to require contact.")
                                    .font(.callout).foregroundStyle(style.secondary)
                            default: searchInputs
                            }
                        }.padding(.trailing,6)
                    }
                    Button("Compare Options", systemImage: "chart.xyaxis.line", action:compare)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    if let failure { Text(failure).font(.callout).foregroundStyle(style.invalid).fixedSize(horizontal:false,vertical:true) }
                }.padding(14).frame(width:318).background(style.ledger)
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        if let comparison {
                            alternatives(comparison)
                            Divider()
                        }
                        let evaluated = Result { try study.run() }
                        switch evaluated {
                        case .success(let report): summary(report)
                        case .failure(let error):
                            Label(error.localizedDescription, systemImage:"exclamationmark.triangle").foregroundStyle(style.invalid)
                        }
                    }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
                }
            }
        }
        .onChange(of: study) { _,_ in clearResults() }
        .onChange(of: objective) { _,_ in clearResults() }
        .onChange(of: bores) { _,_ in clearResults() }
        .onChange(of: preloads) { _,_ in clearResults() }
        .onChange(of: searchStock) { _,_ in clearResults() }
        .onChange(of: searchMetals) { _,_ in clearResults() }
    }

    private func clearResults() { comparison = nil; failure = nil }
    private func resetSearch() {
        objective = .balanced; bores = "0, 10, 14, 18"; preloads = "250, 750, 1000"
        searchMetals = true; searchStock = true; clearResults()
    }

    private func numeric(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title).font(.callout); Spacer()
            TextField(title, value: value, format: .number.precision(.fractionLength(0...6)).grouping(.never))
                .multilineTextAlignment(.trailing).frame(width: 85).labelsHidden().monospacedDigit()
        }
    }

    private func integer(_ title: String, _ value: Binding<Int>) -> some View {
        HStack {
            Text(title).font(.callout); Spacer()
            TextField(title, value: value, format: .number.grouping(.never))
                .multilineTextAlignment(.trailing).frame(width: 85).labelsHidden().monospacedDigit()
        }
    }

    @ViewBuilder private func inputs(_ keys: [String]) -> some View {
        ForEach(Engine.inputFields.filter { keys.contains($0.key) }, id: \.key) { numeric($0.title, $study.inputs[dynamicMember: $0.path]) }
    }
    @ViewBuilder private var driveInputs: some View {
        inputs(["inputNm", "inputRPM"])
        ForEach(study.stages.indices, id: \.self) { i in
            let snapshot = study.stages[i]
            stageEditor(.map($study.stages, get: { $0.indices.contains(i) ? $0[i] : snapshot },
                             set: { if $0.indices.contains(i) { $0[i] = $1 } }), at: i)
        }
        Menu("Add Stage") {
            ForEach(Engine.Kind.allCases, id: \.self) { type in Button(type.title) { study.stages.append(.sample(type)) } }
        }.disabled(study.stages.count >= 8)
        Text("Set efficiency and backlash for each mesh. The initial values are study assumptions. Spiral angles refer to the driven wheel.")
            .font(.callout).foregroundStyle(style.secondary)
        Divider()
        Toggle("Open differential at output", isOn: $study.differential)
        if study.differential { inputs(["leftSpeedFraction", "differentialEfficiency"]) }
    }
    private func stageEditor(_ stage: Binding<Engine.Stage>, at i: Int) -> some View {
        let type = stage.wrappedValue.kind
        return DisclosureGroup {
            VStack(spacing: 8) {
                CasePicker("Type", selection: .map(stage, get: \.kind, set: { $0 = .sample($1) }), label: \.title)
                integer(type == .planetary ? "Sun teeth" : type == .worm ? "Starts" : "Pinion teeth", stage.driverTeeth)
                integer(type == .planetary ? "Ring teeth" : "Wheel teeth", stage.drivenTeeth)
                if type == .planetary { integer("Planets", stage.planets) }
                numeric("Module · mm", stage.moduleMM)
                numeric("Efficiency · 0–1", stage.efficiency)
                numeric("Backlash · mm", stage.lashMM)
                numeric("Pressure angle · °", stage.pressureDegrees)
                if type != .planetary { numeric("Signed spiral · °", stage.spiralDegrees) }
                if type == .bevel { numeric("Face taper · 0–0.6", stage.taper) }
                Button("Remove Stage", role: .destructive) {
                    if study.stages.indices.contains(i), study.stages.count > 1 { study.stages.remove(at: i) }
                }.disabled(study.stages.count == 1)
            }.padding(.vertical, 6)
        } label: {
            HStack {
                Text("\(i + 1) · \(type.title)").bold(); Spacer()
                Text("\(stage.wrappedValue.driverTeeth) → \(stage.wrappedValue.drivenTeeth)").monospacedDigit().foregroundStyle(style.secondary)
            }
        }.padding(8).background(style.paper, in: RoundedRectangle(cornerRadius: 9))
    }
    @ViewBuilder private var shaftInputs: some View {
        Picker("Bearing pair",selection:$study.bearing) {
            ForEach(CatalogBearing.all,id:\.code) { b in
                Text("\(b.code) · Ø\(driveNumber(b.bore)) mm").tag(b.code)
            }
        }
        CasePicker("Shaft", selection: $study.material) { $0.rawValue.capitalized }
        Text("A is at 0 mm. B is at the span. Use negative stations before A, or a station beyond B for an overhang.")
            .font(.callout).foregroundStyle(style.secondary)
        inputs(["spanMM","gearMM","couplingMM","insideMM","preloadN","thrustN","propRadialN","axialFactor"])
        let lengths = document.parameterValues.filter { $0.value.kind == .length }.keys.sorted()
        if !lengths.isEmpty {
            Menu("Use a Model Dimension") {
                ForEach(Engine.inputFields.filter { $0.key.hasSuffix("MM") },id:\.key) { field in
                    Menu(field.title) {
                        ForEach(lengths,id:\.self) { name in
                            Button(name) {
                                if let p = document.parameterValues[name] { study.inputs[keyPath:field.path] = p.value }
                            }
                        }
                    }
                }
            }.help("Copy one evaluated document dimension into this study.")
        }
    }

    @ViewBuilder private var searchInputs: some View {
        CasePicker("Rank by", selection: $objective) { $0.rawValue.capitalized }
        Toggle("Compare all catalog bearings", isOn:$searchStock)
        Toggle("Compare all three metals", isOn:$searchMetals)
        Text("Through bores · mm").font(.headline)
        TextField("Bores", text:$bores)
        Text("Preloads · N").font(.headline)
        TextField("Preloads",text:$preloads)
        Text("Enter up to eight distinct values per list. Separate values with commas and use a decimal point.")
            .font(.callout).foregroundStyle(style.secondary)
        Divider()
        Text("Cost assumptions").font(.headline)
        inputs(["steelCostKg","aluminumCostKg","titaniumCostKg","bearingCost"])
    }

    private func compare() {
        func values(_ text: String) throws -> [Double] {
            try text.split(separator: ",", omittingEmptySubsequences: false).map {
                guard let v = Double($0.trimmingCharacters(in:.whitespaces)), v.isFinite else {
                    throw MCPFailure("Use comma-separated numbers for bores and preloads in Search.")
                }
                return v
            }
        }
        clearResults()
        do {
            var search = Engine.Search()
            search.objective = objective
            search.insideMM = try values(bores)
            search.preloadN = try values(preloads)
            if !searchStock { search.bearings = [study.bearing] }
            if !searchMetals { search.materials = [study.material] }
            comparison = try Engine.optimize(study, search:search)
        } catch { failure = error.localizedDescription }
    }

    @ViewBuilder private func alternatives(_ c: Engine.Comparison) -> some View {
        Text("Design alternatives").font(.title3.bold())
        Text("\(c.evaluated) evaluated   ·   \(c.feasible) within limits   ·   \(c.frontier) Pareto options")
            .monospacedDigit().foregroundStyle(style.secondary)
        if !c.alternatives.isEmpty {
            Text("Top \(c.alternatives.count) · \(objective.rawValue.capitalized). Inspect replaces the study values and leaves the model unchanged.")
                .font(.callout)
            ScrollView(.horizontal) {
                Grid(alignment:.trailing, horizontalSpacing:12, verticalSpacing:6) {
                    row(["Pair", "Metal", "Bore", "Preload", "kg", "Cost", "Yield", "µm", "L10 h", ""])
                        .foregroundStyle(style.secondary)
                    ForEach(c.alternatives.indices, id:\.self) { i in
                        let o = c.alternatives[i]
                        GridRow {
                            Text(o.bearing); Text(o.material.rawValue)
                            Text(driveNumber(o.insideMM)); Text(driveNumber(o.preloadN))
                            Text(driveNumber(o.massKg)); Text(driveNumber(o.estimatedCost))
                            Text(driveNumber(o.yieldFactor)); Text(driveNumber(o.peakDeflectionMM * 1000))
                            Text(o.lifeHours.map(driveNumber) ?? "—")
                            Button("Inspect") {
                                study.bearing = o.bearing; study.material = o.material
                                study.inputs.insideMM = o.insideMM; study.inputs.preloadN = o.preloadN
                                clearResults()
                            }.controlSize(.small)
                        }
                    }
                }.font(.caption.monospacedDigit())
            }
        }
        if !c.rejectedBy.isEmpty {
            let reasons = c.rejectedBy.keys.sorted().map { "\($0) (\(c.rejectedBy[$0] ?? 0))" }
            Text("Rejected by " + reasons.joined(separator:", ")).font(.callout).foregroundStyle(style.secondary)
        }
    }

    private func row(_ cells: [String]) -> some View {
        GridRow {
            ForEach(cells.indices,id:\.self) { i in Text(cells[i]) }
        }
    }

    @ViewBuilder private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment:.leading, spacing:3) {
            Text(label).font(.caption).foregroundStyle(style.secondary)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private func summary(_ report: Engine.Report) -> some View {
        let drive = report.drive, o = report.result
        HStack {
            metric("Reduction", "\(driveNumber(drive.ratio)) ∶ 1")
            metric("Shaft speed", "\(driveNumber(drive.outputRPM)) rpm")
            metric("Shaft torque", "\(driveNumber(drive.outputNm)) N·m")
            metric("Efficiency", "\(driveNumber(drive.efficiency * 100))%")
        }
        HStack {
            metric("Delivered", "\(driveNumber(drive.outputPowerW)) W")
            metric("Power lost", "\(driveNumber(drive.lossW)) W")
            metric("Backlash", "\(driveNumber(drive.outputBacklashDegrees))°")
            metric("Retained", "\(driveNumber(o.remainingPreloadN)) N")
        }
        if !o.violations.isEmpty {
            Label("Outside limits · " + o.violations.joined(separator:", "), systemImage:"exclamationmark.triangle.fill")
                .foregroundStyle(style.invalid)
        }
        ForEach(report.notes,id:\.self) { note in
            Label(note,systemImage:"info.circle").font(.callout)
        }
        DriveResponseChart(report:report,study:study).frame(height:210).clipShape(RoundedRectangle(cornerRadius:12))
        HStack {
            metric("Shaft mass", "\(driveNumber(o.massKg)) kg")
            metric("Pair + stock cost", driveNumber(o.estimatedCost))
            metric("Peak stress", "\(driveNumber(o.maxStressMPa)) MPa")
            metric("Yield factor", "\(driveNumber(o.yieldFactor))×")
        }
        GroupBox("Bearing reactions · \(o.bearing)") {
            ScrollView(.horizontal) {
                Grid(alignment:.trailing, horizontalSpacing:18,verticalSpacing:5) {
                    row(["Seat","Radial N","Axial N","Equiv. N","L10 h","Static ×"]).foregroundStyle(style.secondary)
                    reaction("A", report.supportA)
                    reaction("B", report.supportB)
                }.font(.callout.monospacedDigit())
            }
        }
        stages(drive)
        DisclosureGroup("Screening assumptions") {
            VStack(alignment:.leading,spacing:6) {
                ForEach(Engine.assumptions,id:\.self) { Text($0) }
            }.font(.callout).foregroundStyle(style.secondary).padding(.top,6)
        }
    }

    private func reaction(_ label:String, _ r:Engine.Reaction) -> some View {
        row([label,driveNumber(r.radialN),driveNumber(r.axialN),driveNumber(r.equivalentN),
             r.lifeHours.map(driveNumber) ?? "—",r.staticFactor.map(driveNumber) ?? "—"])
    }

    @ViewBuilder private func stages(_ drive: Engine.Drive) -> some View {
        GroupBox("Power flow · planetary forces per planet") {
            ScrollView(.horizontal) {
                Grid(alignment:.trailing, horizontalSpacing:12,verticalSpacing:5) {
                    row(["Stage","rpm","N·m","Loss W","Lash °","Ft N","Fr N","Fa N"]).foregroundStyle(style.secondary)
                    ForEach(drive.stages.indices,id:\.self) { i in
                        let s = drive.stages[i]
                        row(["\(i+1) · \(s.kind.title)",driveNumber(s.outputRPM),driveNumber(s.outputNm),
                             driveNumber(s.lossW),driveNumber(s.backlashDegrees),driveNumber(s.tangentialN),
                             driveNumber(s.radialN),driveNumber(s.axialN)])
                    }
                }.font(.callout.monospacedDigit())
            }
        }
        if let d = drive.differential {
            Text("Open differential · \(driveNumber(d.torquePerSideNm)) N·m per side · \(driveNumber(d.lossW)) W lost")
                .font(.headline)
            HStack {
                metric("Left · \(driveNumber(d.leftRPM)) rpm", "\(driveNumber(d.leftPowerW)) W")
                metric("Right · \(driveNumber(d.rightRPM)) rpm", "\(driveNumber(d.rightPowerW)) W")
            }
        }
    }
}

private struct IndexInputs {
    var divisions = 37, wormRatio = 40, step = 0
    var circles = DriveEngineering.IndexPlan.standard.map(String.init).joined(separator: ", ")
    var gears = ""

    mutating func prefer(_ circle: Int) {
        let rest = circles.split(whereSeparator: { $0 == "," || $0.isWhitespace }).filter { Int($0) != circle }
        circles = ([String(circle)] + rest.map(String.init)).joined(separator: ", ")
    }

    func calculate() throws -> DriveEngineering.IndexPlan {
        func inventory(_ list: String) throws -> [Int] {
            try list.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map {
                guard let count = Int($0) else { throw MCPFailure("Enter whole numbers separated by commas.") }
                return count
            }
        }
        return try .init(divisions: divisions, wormRatio: wormRatio, circles: inventory(circles),
                         step: step, changeGears: inventory(gears))
    }
}

private struct IndexWorkshop: View {
    @Binding var setup: IndexInputs
    @CurrentWorkspaceStyle private var style

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Dividing head").font(.headline)
                    whole("Worm ratio", $setup.wormRatio)
                    whole("Divisions", $setup.divisions)
                    Text("Hole circles · preferred first").font(.callout)
                    TextField("15, 16, 17, …", text: $setup.circles, axis: .vertical).lineLimit(1...5)
                    Text("Change gears · optional").font(.callout)
                    TextField("24, 48, 40, 64", text: $setup.gears, axis: .vertical).lineLimit(1...4)
                    Text("List each gear once per physical copy. If a fixed plate cannot divide exactly, MacCad checks one and two gear pairs for differential indexing.")
                        .font(.callout).foregroundStyle(style.secondary)
                    Divider()
                    if (2...3600).contains(setup.divisions) {
                        Stepper("Cut \(setup.step + 1) of \(setup.divisions)", value: $setup.step, in: 0...(setup.divisions-1))
                        Slider(value: Binding(get: { Double(setup.step) }, set: { setup.step = Int($0.rounded()) }),
                               in: 0...Double(setup.divisions-1), step: 1).accessibilityLabel("Index position")
                        Button("Return to first cut") { setup.step = 0 }
                    }
                }.padding(15)
            }.frame(width: 264).background(style.ledger)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch Result(catching: setup.calculate) {
                    case .success(let plan): instructions(plan)
                    case .failure(let error):
                        Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(style.invalid)
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: setup.divisions) { _,_ in setup.step = 0 }
    }

    private func whole(_ name: String, _ value: Binding<Int>) -> some View {
        HStack {
            Text(name)
            Spacer()
            TextField(name, value: value, format: .number.grouping(.never))
                .multilineTextAlignment(.trailing).frame(width: 75).labelsHidden()
        }
    }

    @ViewBuilder private func instructions(_ plan: DriveEngineering.IndexPlan) -> some View {
        IndexSector(plan: plan).aspectRatio(720.0/398, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        if let d = plan.differential {
            Text("Differential indexing · \(d.referenceDivisions) reference divisions").font(.headline)
            Text(d.changes.map { "\($0.driver) → \($0.driven)" }.joined(separator: "   ·   ")).font(.title3.monospacedDigit())
            Text("Work spindle to plate, driver first. Turn the plate \(driveNumber(abs(d.plateTurnsPerWorkTurn))) turns per spindle revolution \(d.plateTurnsPerWorkTurn > 0 ? "with" : "against") the crank. Choose idlers for direction. Check physical spacing and gear compatibility.")
        } else {
            Text("Simple indexing · fixed plate").font(.headline)
        }
        Text(plan.holes == 0 ? "Use complete crank turns. The pin returns to the same hole." :
             "Count spaces after the starting pin. Set the arms to span \(plan.sectorPins) holes including both ends. After each move, bring the trailing arm up to the pin.")
        if !plan.alternatives.isEmpty && plan.holes > 0 {
            Text("Other exact circles").font(.headline)
            ForEach(plan.alternatives, id: \.circle) { other in
                Button("Use \(other.holes) spaces on the \(other.circle)-hole circle") {
                    setup.prefer(other.circle)
                }
            }
        }
    }
}

struct IndexSector: View {
    let plan: DriveEngineering.IndexPlan

    var body: some View {
        Canvas { ctx, size in
            let scale = min(size.width / 720, size.height / 398)
            ctx.scaleBy(x: scale, y: scale)
            let brass = Color(red: 1, green: 0.74, blue: 0.4)
            let ice = Color(red: 0.60, green: 0.76, blue: 0.86)
            let mint = Color(red: 0.4, green: 0.98, blue: 0.8)
            let navy = Color(red: 0.025, green: 0.064, blue: 0.1)
            let center = CGPoint(x: 186, y: 199)
            func label(_ text: String, _ point: CGPoint, _ pt: Double, _ color: Color, _ anchor: UnitPoint = .leading) {
                let font = Font.system(size: pt, weight: pt > 20 ? .bold : .semibold, design: .rounded)
                ctx.draw(Text(text).font(font).monospacedDigit().foregroundStyle(color), at: point, anchor: anchor)
            }
            func point(_ n: Int, _ radius: Double) -> CGPoint {
                let a = Double(n) * 2 * .pi / Double(plan.circle)
                return CGPoint(x: center.x + sin(a) * radius, y: center.y - cos(a) * radius)
            }
            let plate = Path.circle(center: center, radius: 161)
            ctx.fill(plate, with: .linearGradient(Gradient(colors: [.init(red: 0.18, green: 0.31, blue: 0.39), navy]),
                                                  startPoint: .zero, endPoint: CGPoint(x: 295, y: 354)))
            for ring in [81.0, 87, 112, 147, 160] {
                ctx.stroke(.circle(center: center, radius: ring), with: .color(ice.opacity(0.55)))
            }
            for tick in 0..<120 {
                let a = Double(tick) * .pi / 60
                let r = tick % 5 == 0 ? 148.0 : 153
                ctx.strokeLine(.init(x: center.x + sin(a)*r,y: center.y - cos(a)*r),
                               .init(x: center.x + sin(a)*158,y: center.y - cos(a)*158),
                               color: tick % 5 == 0 ? ice : ice.opacity(0.4))
            }
            let from = plan.startHole - 1, to = from + plan.holes
            if plan.holes > 0 {
                var arc = Path()
                arc.addArc(center: center, radius: 100, startAngle: .degrees(360 * Double(from) / Double(plan.circle) - 90),
                           endAngle: .degrees(360 * Double(to) / Double(plan.circle) - 90), clockwise: false)
                ctx.stroke(arc, with: .color(brass.opacity(0.68)), lineWidth: 7)
            }
            for n in [from,to] {
                ctx.strokeLine(point(n, 80), point(n, 146), color: n == to ? mint : brass, width: 4, lineCap: .round)
            }
            for i in 0..<plan.circle {
                let pos = point(from + i, 130)
                let radius = min(8.5, 310 / Double(plan.circle))
                let fill = i == plan.holes ? mint : i <= plan.holes ? brass : navy
                let hole = Path.circle(center: pos, radius: radius)
                ctx.fill(hole, with: .color(fill))
                if radius >= 3 { ctx.stroke(hole, with: .color(ice.opacity(0.7))) }
            }
            label("CUT", CGPoint(x: 186, y: 162), 16, ice, .center)
            label("\(plan.step + 1)", center, 43, .white, .center)
            label("OF \(plan.divisions)", CGPoint(x: 186, y: 237), 16, ice, .center)
            label(plan.differential == nil ? "FIXED PLATE" : "DIFFERENTIAL", .init(x: 378,y: 53), 16, mint)
            label("\(plan.wormRatio)∶1", .init(x: 685,y: 53), 17, ice, .trailing)
            label("\(plan.turns) + \(plan.holes)/\(plan.circle)", .init(x: 378,y: 106), 39, .white)
            label("Crank turns per cut", .init(x: 378,y: 145), 17, ice)
            ctx.strokeLine(.init(x: 378, y: 174),.init(x: 684, y: 174),color: ice.opacity(0.4))
            label("Pin   \(plan.startHole)  →  \(plan.endHole)", .init(x: 378,y: 211), 26, brass)
            label("\(plan.holes) spaces   ·   \(plan.circle)-hole circle", .init(x: 378,y: 247), 18, ice)
            label("WORKPIECE  /  DEGREES", .init(x: 378,y: 305), 15, mint)
            label("\(driveNumber(plan.angleDegrees))°   →   \(driveNumber(plan.nextAngleDegrees))°", .init(x: 378,y: 343), 23, .white)
        }
        .background(Color(red: 0.032, green: 0.08, blue: 0.115))
        .accessibilityLabel("\(plan.turns) crank turns and \(plan.holes) spaces on the \(plan.circle)-hole circle, from hole \(plan.startHole) to \(plan.endHole).")
    }
}
