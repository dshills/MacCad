import SwiftUI
import Charts
import MacCadCore

@MainActor
struct MechanicalDesignSheet: View {
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void
    @State var calculate = false
    @State private var search = ""
    @State private var code = "7208BW"
    @State private var mode = "detailed"
    @State private var axis = "Z"
    @State private var reverse = false
    @State private var position = ["0", "0", "0"]
    @State private var wall = "7"
    @State private var clearance = "0.02"
    @State private var length = ""
    @State private var dimensionsByKey = [String:String]()
    @State private var error: String?
    @State var calculation = MechanicalCalculation.bearing
    @State private var inputs: [String:String] = [:]
    @State private var measuring = false
    @State private var inertiaError: String?
    @State private var rating = "7208BW"

    private var bearing: CatalogBearing? { CatalogBearing.all.first { $0.code == code } }
    private var mechanism: MechanismPart? { MechanismPart(rawValue:code) }
    private var stock: DriveStock? { DriveStock(rawValue:code) }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Image(systemName:"gearshape.2").font(.title).foregroundStyle(.tint)
                Text("Mechanical Design").font(.title2.bold())
                Spacer()
                Picker("Task",selection:$calculate) {
                    Text("Components").tag(false)
                    Text("Calculations").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:260)
            }.padding(16)
            Divider()
            HStack(spacing:0) {
                VStack(alignment:.leading,spacing:8) {
                    if !calculate {
                        TextField("Find a part or size",text:$search).textFieldStyle(.roundedBorder)
                    }
                    ScrollView {
                        VStack(alignment:.leading,spacing:4) {
                            if calculate {
                                ForEach(MechanicalCalculation.allCases,id:\.self) { item in
                                    option(item.title, isSelected:item == calculation) { calculation = item; inputs = [:] }
                                }
                            } else {
                                let list = CatalogBearing.all.filter { matches($0.code + " " + $0.description + " " + String(Int($0.bore))) }
                                let parts = DriveStock.allCases.filter { matches($0.rawValue + " " + $0.entry.name) }
                                let mechanisms = MechanismPart.allCases.filter { matches($0.rawValue + " " + $0.name) }
                                if !mechanisms.isEmpty { group("Mechanisms") }
                                ForEach(mechanisms,id:\.self) { item in
                                    option(item.name, detail:item.rawValue, isSelected:code == item.rawValue) { choose(item.rawValue) }
                                }
                                if !list.isEmpty { group("NSK bearings") }
                                ForEach(list,id:\.code) { b in
                                    option(b.code, detail:dimensions(b), isSelected:code == b.code) { choose(b.code) }
                                }
                                if !parts.isEmpty { group("Layout parts") }
                                ForEach(parts,id:\.self) { part in
                                    option(part.entry.name, detail:part.rawValue, isSelected:code == part.rawValue) { choose(part.rawValue) }
                                }
                                if list.isEmpty && parts.isEmpty && mechanisms.isEmpty { Text("No matching components").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }.padding(12).frame(width:236).background(.quaternary.opacity(0.4))
                Divider()
                ScrollView {
                    VStack(alignment:.leading, spacing:14) {
                        if calculate { calculator } else { component }
                    }.padding(20).frame(maxWidth:.infinity,alignment:.leading)
                }
            }
            Divider()
            HStack {
                if let error, !calculate { Text(error).font(.callout).foregroundStyle(.red).lineLimit(3) }
                Spacer()
                Button(calculate ? "Done" : "Cancel",action:close).keyboardShortcut(.cancelAction)
                if !calculate {
                    Button("Preview in Model",action:preview).keyboardShortcut(.defaultAction)
                        .disabled(!document.canStartFeature || !matchesChosen)
                }
            }.padding(14)
        }.background(Color(nsColor:.windowBackgroundColor))
    }

    private func dimensions(_ b: CatalogBearing) -> String {
        "\(Int(b.bore)) × \(Int(b.od)) × \(Int(b.width)) mm"
    }

    private func matches(_ value: String) -> Bool { search.isEmpty || value.localizedCaseInsensitiveContains(search) }
    private var matchesChosen: Bool {
        if let b = bearing { return matches(b.code + " " + b.description + " " + String(Int(b.bore))) }
        return matches(code + " " + (stock?.entry.name ?? mechanism?.name ?? ""))
    }

    private func choose(_ key: String) {
        code = key
        dimensionsByKey = [:]
        if mechanism != nil || (stock != nil && mode == "housing") { mode = "detailed" }
        length = stock?.entry.length.map { String($0) } ?? ""
        error = nil
    }

    private func group(_ title: String) -> some View {
        Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.top,8).padding(.leading,8)
    }

    private func option(_ name: String, detail: String? = nil, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            HStack {
                Text(name).fontWeight(isSelected ? .semibold : .regular)
                Spacer()
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }.padding(8).contentShape(Rectangle())
                .background(isSelected ? Color.accentColor.opacity(0.17) : .clear, in:RoundedRectangle(cornerRadius:7))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var component: some View {
        if !matchesChosen {
            Text("Select a matching component.").foregroundStyle(.secondary)
        } else {
            if let b = bearing {
                HStack(spacing:22) {
                    BearingIllustration(bearing:b).frame(width:142,height:142)
                    VStack(alignment:.leading,spacing:6) {
                        Text("NSK \(code)").font(.title2.weight(.semibold))
                        Text(b.description)
                        Text(dimensions(b)).font(.headline).monospacedDigit().foregroundStyle(.tint)
                        Text("Dynamic \(Int(b.dynamicN)) N  ·  Static \(Int(b.staticN)) N").font(.callout)
                        Button("Estimate bearing life") { rating = code; calculation = .bearing; inputs = [:]; calculate = true }
                    }
                }
                Text("Shaft shoulder ≥ \(b.shaftMin.formatted()) mm   ·   Housing shoulder ≤ \(b.housingMax.formatted()) mm   ·   Fillet ≤ \(b.filletMax.formatted()) mm")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let stock {
                Label(stock.entry.name,systemImage:"shippingbox").font(.title2.weight(.semibold))
                Text(stock.entry.mounting)
                if stock.entry.length != nil {
                    HStack { Text("Length (mm)"); TextField("Length",text:$length).frame(width:90) }
                }
            } else if let mechanism {
                mechanismEditor(mechanism)
            }
            Divider()
            if mechanism == nil {
                Picker("Build",selection:$mode) {
                    Text("Envelope").tag("envelope")
                    Text("Detailed").tag("detailed")
                    if bearing != nil { Text("Housing").tag("housing") }
                }.pickerStyle(.segmented)
            }
            HStack {
                Picker("Axis",selection:$axis) {
                    ForEach(["X","Y","Z"],id:\.self) { Text($0) }
                }.pickerStyle(.segmented).frame(width:185)
                if bearing != nil && mode != "envelope" { Toggle("Reverse",isOn:$reverse) }
            }
            HStack {
                Text(stock == .screw ? "Seat (mm)" : "Center (mm)")
                ForEach(0..<3,id:\.self) { i in
                    let label = ["X","Y","Z"][i]
                    Text(label).foregroundStyle(.secondary)
                    TextField(label,text:$position[i]).accessibilityLabel(label + " coordinate")
                }
            }
            if mode == "housing" {
                HStack {
                    Text("Wall (mm)"); TextField("Wall",text:$wall)
                    Text("Radial gap (mm)"); TextField("Radial gap",text:$clearance)
                }
            }
            Text(bearing == nil ? "Layout geometry. Confirm dimensions and interfaces against the intended part." : "Nominal interfaces. Internal geometry is illustrative. Verify fits and preload separately.")
                .foregroundStyle(.secondary).font(.callout)
        }
    }

    private func draft(_ item: MechanismPart) -> Result<MechanismPart.Design,Error> {
        Result {
            try item.design(frame:PartFrame(center:.zero,axis:.init(0,0,1)),
                            prefix:"m\(document.part.package.manifest.revision)", inputs:dimensionsByKey.mapValues(parse))
        }
    }

    @ViewBuilder private func mechanismEditor(_ item: MechanismPart) -> some View {
        Label(item.name, systemImage:"gearshape.2").font(.title2.weight(.semibold))
        Text(item.detail).foregroundStyle(.secondary)
        Grid(alignment:.leading, horizontalSpacing:16, verticalSpacing:8) {
            ForEach(item.fields,id:\.key) { field in
                GridRow {
                    Text(field.label)
                    TextField(field.label,text:Binding(
                        get:{ dimensionsByKey[field.key] ?? field.sample.formatted() },
                        set:{ dimensionsByKey[field.key] = $0; error = nil }
                    )).frame(width:88).accessibilityLabel(field.label)
                    Text("\(field.range.lowerBound.formatted())–\(field.range.upperBound.formatted())")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        switch draft(item) {
        case .success(let design):
            VStack(alignment:.leading,spacing:6) {
                Text(design.summary).font(.headline).monospacedDigit().foregroundStyle(.tint)
                if !design.trace.isEmpty {
                    let key = item == .cam ? "liftMM" : "speedRatio"
                    Chart(design.trace.indices,id:\.self) { i in
                        let point = design.trace[i]
                        LineMark(x:.value("Degrees",point["inputDegrees"] ?? 0), y:.value(key,point[key] ?? 0))
                    }.frame(height:74).chartXScale(domain:0...360)
                    Text(item == .cam ? "Lift (mm) over one revolution" : "Output / input speed over one revolution")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !design.recipe.definitions.isEmpty {
                    Text("Linked parameters  " + design.recipe.definitions.map(\.name).joined(separator:", "))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(10).frame(maxWidth:.infinity, alignment:.leading)
                .background(Color.accentColor.opacity(0.07),in:RoundedRectangle(cornerRadius:8))
        case .failure(let problem):
            Label(problem.localizedDescription,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    private func parse(_ s: String) throws -> Double {
        let raw = s.trimmingCharacters(in:.whitespaces).replacingOccurrences(of:Locale.current.decimalSeparator ?? ".",with:".")
        guard let n = Double(raw), n.isFinite else { throw MCPFailure("Enter a number for each dimension.") }
        return n
    }

    private func preview() {
        do {
            let manifest = document.part.package.manifest
            var args: MacCadMCP.Object = ["revision":manifest.revision, "code":code, "axis":axis.lowercased(),
                                           "part":mode, "centerMM":try position.map(parse), "preview":true]
            if mode == "housing" {
                args["wallMM"] = try parse(wall)
                args["radialClearanceMM"] = try parse(clearance)
                args["prefix"] = "carrier_\(manifest.revision)"
            }
            if mechanism != nil { args["dimensions"] = try dimensionsByKey.mapValues(parse) }
            if bearing != nil { args["reverse"] = reverse }
            if stock?.entry.length != nil { args["lengthMM"] = try parse(length) }
            _ = try client.insertMechanicalPart(.init(values:args), in:document)
            close()
        } catch { self.error = error.localizedDescription }
    }

    private func value(_ field: MechanicalCalculation.Field) -> String { inputs[field.key] ?? String(field.sample) }

    private var answer: Result<MechanicalCalculation.Result, Error> {
        Result {
            var numbers = [String:Double]()
            for field in calculation.fields { numbers[field.key] = try parse(value(field)) }
            return try calculation.evaluate(numbers, bearing:CatalogBearing.all.first { $0.code == rating })
        }
    }

    private func measureInertia(_ index: Int) {
        let part = document.part
        measuring = true
        inertiaError = nil
        Task {
            defer { measuring = false }
            do {
                let bodies = part.visibleAssembledBodies
                let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
                let densities = bodies.compactMap { records[$0.id]?.densityKgM3 }
                guard !bodies.isEmpty, densities.count == bodies.count, part.rebuildIssues.isEmpty else {
                    throw MCPFailure("Show the rotating parts only. Assign each a density and repair any failed features.")
                }
                let moments = try await document.geometry.physicalMassProperties(
                    of: bodies.map { $0.scene.solid }, densitiesKgM3: densities)
                guard part.evaluationID == document.part.evaluationID, calculation == .spinUp else { return }
                inputs["loadInertiaKgM2"] = String(moments.diagonal[index])
            } catch { inertiaError = error.localizedDescription }
        }
    }

    @ViewBuilder private var calculator: some View {
        HStack {
            Text(calculation.title).font(.title2.bold())
            Spacer()
            Button("Reset inputs") { inputs = [:] }
        }
        if calculation == .bearing {
            Picker("Bearing",selection:$rating) {
                ForEach(CatalogBearing.all,id:\.code) { b in Text("NSK \(b.code)   ·   \(dimensions(b))").tag(b.code) }
            }
        }
        if calculation == .spinUp {
            HStack {
                Text("Visible inertia through center of mass")
                Spacer()
                ForEach(0..<3, id: \.self) { i in
                    Button(["X","Y","Z"][i]) { measureInertia(i) }.disabled(measuring)
                }
            }
            if let inertiaError { Text(inertiaError).foregroundStyle(.red) }
        }
        if calculation == .transmission, case let .success(report) = answer {
            let numbers = Dictionary(uniqueKeysWithValues: calculation.fields.compactMap { field in
                (try? parse(value(field))).map { (field.key, $0) }
            })
            TransmissionPanel(document:document,report:report,inputs:numbers,close:close)
        }
        ForEach(calculation.fields,id:\.key) { field in
            HStack {
                Text(field.label)
                Spacer()
                TextField(field.label,text:Binding(get:{ value(field) },set:{ inputs[field.key] = $0 }))
                    .multilineTextAlignment(.trailing).frame(width:170)
            }
        }
        switch answer {
        case .success(let result):
            if calculation == .spinUp {
                let stalled = (result.values["startMarginNm"] ?? 0) <= 0
                Label(stalled ? "Stalled at rest" : "Output speed · rpm", systemImage:stalled ? "exclamationmark.triangle" : "gauge.with.dots.needle.67percent")
                    .font(.headline).foregroundStyle(stalled ? Color.orange : Color.accentColor)
                Chart(result.trace.indices, id: \.self) { i in
                    LineMark(x:.value("Seconds",result.trace[i]["seconds"] ?? 0),
                             y:.value("Output rpm",result.trace[i]["outputRPM"] ?? 0))
                }.chartXAxisLabel("Time under power · s").frame(height:145)
            }
            VStack(alignment:.leading,spacing:6) {
                ForEach(result.values.keys.sorted(),id:\.self) { key in
                    HStack {
                        Text(Self.labels[key] ?? TransmissionAnalysis.labels[key] ?? key)
                        Spacer()
                        Text((result.values[key] ?? 0).formatted(.number.precision(.significantDigits(1...7))))
                            .font(.headline).monospacedDigit().foregroundStyle(.tint)
                    }
                }
            }.padding(12).background(.tint.opacity(0.08),in:RoundedRectangle(cornerRadius:10)).textSelection(.enabled)
            Text(result.equation).font(.callout.weight(.medium)).textSelection(.enabled)
            Text(result.limits).font(.callout).foregroundStyle(.secondary)
        case .failure(let issue): Text(issue.localizedDescription).foregroundStyle(.red)
        }
    }

    private static let labels = [
        "motorRPM":"Motor speed · rpm", "seconds":"Elapsed · s", "accelerationRadSec2":"Final acceleration · rad/s²",
        "motorTorqueNm":"Motor torque · N·m", "loadTorqueNm":"Resisting torque · N·m", "motorPowerW":"Motor shaft power · W",
        "kineticJ":"Stored kinetic energy · J", "startMarginNm":"Start margin · N·m",
        "initialAccelerationRadSec2":"Initial acceleration · rad/s²", "steadyRPM":"Steady output · rpm", "secondsTo95":"Time to 95% · s",
        "outputRPM":"Output speed · rpm", "outputTorqueNm":"Output torque · N·m", "outputPowerW":"Output power · W", "ratio":"Ratio",
        "dynamicRatingN":"Dynamic rating · N", "lifeHours":"Basic rating life · hours", "lifeMillionRev":"Life · million revolutions",
        "midspanMM":"Deflection · mm","secondMomentMM4":"Second moment · mm⁴", "bendingStressMPa":"Bending stress · MPa",
        "forceN":"Force · N","rateNPerMM":"Spring rate · N/mm","centersMM":"Center distance · mm","lengthMM":"Pitch length · mm",
        "smallWrapDegrees":"Small pulley wrap · °","loadPerBoltN":"Per bolt · N", "tensionMPa":"Tensile stress · MPa",
        "requiredAreaMM2":"Required area per bolt · mm²","utilization":"Utilization", "growthMM":"Change · mm","finalLengthMM":"Final length · mm"
    ]
}

private struct BearingIllustration: View {
    let bearing: CatalogBearing
    var body: some View {
        Canvas { context, size in
            let outer = min(size.width,size.height)*0.46, inner = outer*bearing.bore/bearing.od
            let center = CGPoint(x:size.width/2, y:size.height/2)
            let gap = outer-inner, pitch = (outer+inner)/2, ball = gap*0.21
            func disc(_ r: Double, at c: CGPoint) -> Path {
                Path(ellipseIn:CGRect(x:c.x-r, y:c.y-r, width:2*r, height:2*r))
            }
            let metal = GraphicsContext.Shading.linearGradient(Gradient(colors:[.white,.gray,.white,.gray,.white]),
                                                               startPoint:.zero,endPoint:CGPoint(x:size.width,y:size.height))
            for r in [outer,inner] {
                context.stroke(disc(r,at:center),with:.color(.cyan.opacity(0.65)),lineWidth:1)
            }
            for r in [outer-gap*0.12,inner+gap*0.12] {
                context.stroke(disc(r,at:center),with:metal,lineWidth:gap*0.2)
            }
            context.stroke(disc(pitch,at:center),with:.color(.orange.opacity(0.85)),lineWidth:ball*0.5)
            let count = Int(Double.pi*pitch/(ball*1.3))
            for i in 0..<count {
                let a = Double(i)*2*Double.pi/Double(count)
                let point = CGPoint(x:center.x+pitch*cos(a), y:center.y+pitch*sin(a))
                let light = CGPoint(x:point.x-ball/3,y:point.y-ball/2)
                context.fill(disc(ball,at:point),with:.radialGradient(Gradient(colors:[.white,.gray,.black]),center:light,startRadius:0,endRadius:ball*1.7))
            }
        }.background(Color(red:0.04,green:0.09,blue:0.15),in:RoundedRectangle(cornerRadius:12))
        .accessibilityLabel("Bearing layout illustration")
    }
}
