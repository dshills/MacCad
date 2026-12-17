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
        let chart = DriveResponseChart(report: report, study: study).frame(width: 720, height: 270)
        let renderer = ImageRenderer(content: chart)
        renderer.scale = 2
        guard let cg = renderer.cgImage, let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        else { throw MCPFailure("Could not render the shaft response.") }
        return data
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
                    .foregroundStyle(color), at: CGPoint(x:x, y:y), anchor: anchor)
            }
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ weight: Double = 1) {
                var path = Path(); path.move(to:a); path.addLine(to:b)
                context.stroke(path, with:.color(color), lineWidth:weight)
            }
            text("OUTPUT SHAFT   /   mm", 15, 17, secondary, .leading)
            text("\(report.result.bearing)   ·   Ø\(driveNumber(report.result.shaftMM))", width-15, 17, .white, .trailing)
            let rail = CGRect(x:margin,y:shaft-7,width:width-2*margin,height:14)
            context.fill(Path(roundedRect:rail,cornerRadius:3),
                         with:.linearGradient(Gradient(colors:[.gray,.white,.gray,.black]),
                                              startPoint:.init(x:0,y:shaft-7),endPoint:.init(x:0,y:shaft+8)))
            for (station,name,color) in [(study.inputs.gearMM,"Drive",copper), (study.inputs.couplingMM,"Load",mint),
                                         (0.0,"A",ice), (study.inputs.spanMM,"B",ice)] {
                let pos = x(station)
                line(.init(x:pos,y:shaft-10), .init(x:pos,y:height-38), color.opacity(0.32))
                let bearing = name == "A" || name == "B"
                let box = CGRect(x:pos-7,y:shaft-13,width:14,height:26)
                context.fill(Path(roundedRect:box,cornerRadius:3), with:.color(color.opacity(0.78)))
                context.stroke(Path(roundedRect:box,cornerRadius:3), with:.color(color))
                text(name, pos, bearing ? shaft+24 : shaft-24, color)
            }
            for i in 0...3 {
                let y = base + Double(i)/3 * (height - 44 - base)
                line(.init(x:margin,y:y),.init(x:width-margin,y:y),.white.opacity(i == 0 ? 0.4 : 0.12))
            }
            var path = Path()
            let scale = max(report.result.peakDeflectionMM, 1e-15)
            for (i,s) in report.trace.enumerated() {
                let p = CGPoint(x:x(s.xMM), y:base + (height - 48 - base) * s.deflectionMM / scale)
                if i == 0 { path.move(to:p) } else { path.addLine(to:p) }
            }
            context.stroke(path, with:.color(ice), lineWidth:2.5)
            path.addLine(to: .init(x:x(maxX),y:base)); path.addLine(to:.init(x:x(minX),y:base)); path.closeSubpath()
            context.fill(path, with:.linearGradient(Gradient(colors:[ice.opacity(0.02), ice.opacity(0.35)]),
                                                    startPoint:.init(x:0,y:base), endPoint:.init(x:0,y:height-40)))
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
                    Text("Independent study · Starts with Nautilus dimensions").font(.callout).foregroundStyle(style.secondary)
                }
                Spacer()
                Button("Reset to Nautilus") { study = .init(); resetSearch() }
                Button("Done",action:close).keyboardShortcut(.defaultAction)
            }.padding(16)
            Divider()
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
        }.background(style.window).tint(style.controlTint)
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
            Text(title).font(.callout)
            Spacer()
            TextField(title, value:value, format:.number.precision(.fractionLength(0...6)).grouping(.never))
                .multilineTextAlignment(.trailing).frame(width:85).labelsHidden().monospacedDigit()
        }
    }

    private func integer(_ title:String, _ value:Binding<Int>) -> some View {
        HStack {
            Text(title).font(.callout); Spacer()
            TextField(title, value:value, format:.number.grouping(.never))
                .multilineTextAlignment(.trailing).frame(width:85).labelsHidden().monospacedDigit()
        }
    }

    @ViewBuilder private func inputs(_ keys: [String]) -> some View {
        ForEach(Engine.inputFields.filter { keys.contains($0.key) },id:\.key) { field in
            numeric(field.title, $study.inputs[dynamicMember:field.path])
        }
    }
    @ViewBuilder private var driveInputs: some View {
        inputs(["inputNm","inputRPM"])
        ForEach(study.stages.indices,id:\.self) { i in
            let snapshot = study.stages[i]
            stageEditor(Binding(get: { study.stages.indices.contains(i) ? study.stages[i] : snapshot },
                                set: { if study.stages.indices.contains(i) { study.stages[i] = $0 } }), at:i)
        }
        Menu("Add Stage") {
            ForEach(Engine.Kind.allCases,id:\.self) { type in
                Button(type.title) { study.stages.append(.sample(type)) }
            }
        }.disabled(study.stages.count >= 8)
        Text("Set efficiency and backlash for each mesh. The initial values are study assumptions. Spiral angles refer to the driven wheel.")
            .font(.callout).foregroundStyle(style.secondary)
        Divider()
        Toggle("Open differential at output", isOn:$study.differential)
        if study.differential { inputs(["leftSpeedFraction","differentialEfficiency"]) }
    }
    private func stageEditor(_ stage:Binding<Engine.Stage>, at i:Int) -> some View {
        let type = stage.wrappedValue.kind
        return DisclosureGroup {
            VStack(spacing:8) {
                Picker("Type",selection:Binding(get:{ type },set:{ stage.wrappedValue = .sample($0) })) {
                    ForEach(Engine.Kind.allCases,id:\.self) { Text($0.title) }
                }
                integer(type == .planetary ? "Sun teeth" : type == .worm ? "Starts" : "Pinion teeth", stage.driverTeeth)
                integer(type == .planetary ? "Ring teeth" : "Wheel teeth", stage.drivenTeeth)
                if type == .planetary { integer("Planets",stage.planets) }
                numeric("Module · mm",stage.moduleMM)
                numeric("Efficiency · 0–1",stage.efficiency)
                numeric("Backlash · mm",stage.lashMM)
                numeric("Pressure angle · °",stage.pressureDegrees)
                if type != .planetary { numeric("Signed spiral · °",stage.spiralDegrees) }
                if type == .bevel { numeric("Face taper · 0–0.6",stage.taper) }
                Button("Remove Stage",role:.destructive) {
                    if study.stages.indices.contains(i), study.stages.count > 1 { study.stages.remove(at:i) }
                }.disabled(study.stages.count == 1)
            }.padding(.vertical,6)
        } label: {
            HStack {
                Text("\(i+1) · \(type.title)").bold(); Spacer()
                Text("\(stage.wrappedValue.driverTeeth) → \(stage.wrappedValue.drivenTeeth)").monospacedDigit().foregroundStyle(style.secondary)
            }
        }.padding(8).background(style.paper,in: RoundedRectangle(cornerRadius:9))
    }
    @ViewBuilder private var shaftInputs: some View {
        Picker("Bearing pair",selection:$study.bearing) {
            ForEach(CatalogBearing.all,id:\.code) { b in
                Text("\(b.code) · Ø\(driveNumber(b.bore)) mm").tag(b.code)
            }
        }
        Picker("Shaft",selection:$study.material) {
            ForEach(Engine.Alloy.allCases,id:\.self) { Text($0.rawValue.capitalized) }
        }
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
        Picker("Rank by",selection:$objective) {
            ForEach(Engine.Objective.allCases,id:\.self) { Text($0.rawValue.capitalized) }
        }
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
