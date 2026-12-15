import SwiftUI
import MacCadCore

struct TransmissionDiagram: View {
    let report: MechanicalCalculation.Result
    let fraction: Double
    private static let size = CGSize(width: 600, height: 320)

    @MainActor static func png(_ result: MechanicalCalculation.Result, fraction: Double) throws -> Data {
        let view = TransmissionDiagram(report:result, fraction:fraction).frame(width:size.width,height:size.height)
        let renderer = ImageRenderer(content:view)
        renderer.scale = 2
        guard let cg = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:]) else {
            throw MCPFailure("Could not render the transmission diagram.")
        }
        return data
    }

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x:size.width/600, y:size.height/320)
            draw(&context)
        }.aspectRatio(600.0/320,contentMode:.fit)
    }

    private func draw(_ context: inout GraphicsContext) {
        let v = report.values, rows = report.trace
        guard let span = rows.last?["xMM"], span > 0 else { return }
        let ice = Color(red:0.40,green:0.88,blue:1)
        let copper = Color(red:1,green:0.68,blue:0.28)
        let mute = Color(red:0.62,green:0.72,blue:0.82)
        let ink = Color(red:0.035,green:0.060,blue:0.10)
        let frame = CGRect(origin:.zero,size:Self.size)
        context.fill(Path(frame),with:.linearGradient(Gradient(colors:[Color(red:0.07,green:0.14,blue:0.22),ink]),
                                                       startPoint:.zero,endPoint:CGPoint(x:280,y:320)))
        func label(_ s:String,_ x:Double,_ y:Double,_ pt:CGFloat,_ color:Color = .white,_ anchor: UnitPoint = .leading) {
            let text = Text(verbatim:s).font(.system(size:pt,weight:.semibold,design:.rounded).monospacedDigit()).foregroundColor(color)
            context.draw(text,at:CGPoint(x:x,y:y),anchor:anchor)
        }
        func line(_ a:CGPoint,_ b:CGPoint,_ color:Color,_ width:Double = 1) {
            var path = Path()
            path.move(to:a)
            path.addLine(to:b)
            context.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:width,lineCap:.round))
        }
        func box(_ rect:CGRect,_ radius:Double,_ color:Color) {
            context.fill(Path(roundedRect:rect,cornerRadius:radius),with:.color(color))
        }
        func number(_ n:Double) -> String { n.formatted(.number.precision(.significantDigits(1...4))) }
        func value(_ key:String) -> Double { v[key] ?? 0 }
        let stress = value("equivalentMPa"), deflection = value("peakDeflectionMM")
        let gap = value("hotRadialMM") - deflection*fraction
        let gearX = 50 + 500*(value("wheelPositionMM")/span)
        label("OUTPUT SHAFT",22,23,13,ice)
        label("Load  \(Int((fraction*100).rounded()))%",578,23,14,copper,.trailing)
        line(CGPoint(x:20,y:41),CGPoint(x:580,y:41),mute.opacity(0.35))
        let stages = [("INPUT",value("inputNm"),value("inputRPM")),("COUNTERSHAFT",value("intermediateNm"),value("intermediateRPM")),("OUTPUT",value("outputTorqueNm"),value("outputRPM"))]
        for (i,stage) in stages.enumerated() {
            let x = 22 + Double(i)*193
            label(stage.0,x,60,11,mute)
            label(number(stage.1*fraction)+" N·m",x,81,17)
            label(number(stage.2)+" rpm",x+98,81,13,mute)
        }
        for i in 1..<10 {
            let x = 50 + Double(i)*50
            line(CGPoint(x:x,y:125),CGPoint(x:x,y:205),mute.opacity(0.12))
        }
        for y in [138.0,160,182] { line(CGPoint(x:26,y:y),CGPoint(x:574,y:y),mute.opacity(0.2)) }
        for x in [50.0,550] {
            box(.init(x:x-16,y:116,width:32,height:44),5,mute.opacity(0.25))
            for y in [123.0,153] {
                context.fill(Path(ellipseIn:CGRect(x:x-5,y:y-5,width:10,height:10)),with:.color(ice))
            }
        }
        let arm = value("loadDeflectionMM") / max(deflection,1e-20)
        let wheelY = 138 + 49*fraction*arm
        box(.init(x:gearX-9,y:wheelY-20,width:18,height:40),3,copper.opacity(0.65))
        line(.init(x:gearX,y:103),.init(x:gearX,y:wheelY-13),copper,2)
        for dx in [-5.0,5] { line(.init(x:gearX+dx,y:wheelY-20),.init(x:gearX,y:wheelY-13),copper,2) }
        var prior: CGPoint?
        for row in rows {
            let x = 50+500*(row["xMM"] ?? 0)/span
            let y = 138 + 49*fraction*(row["deflectionMM"] ?? 0)/max(deflection,1e-20)
            let point = CGPoint(x:x,y:y)
            if let prior {
                let level = min(1, fraction*(row["equivalentMPa"] ?? 0)/max(stress,1e-20))
                let color = Color(hue:0.55*(1-level)+0.03,saturation:0.80,brightness:0.98)
                line(prior,point,color,11)
                line(.init(x:prior.x,y:prior.y-3), .init(x:x,y:y-3),.white.opacity(0.48),1.5)
            }
            prior = point
        }
        label("A   \(number(value("leftRadialN")*fraction)) N",22,219,14,ice)
        label("B   \(number(value("rightRadialN")*fraction)) N",578,219,14,ice,.trailing)
        label("Span \(number(span)) mm   ·   Bend exaggerated",300,219,12,mute,.center)
        let cards = [("PEAK STRESS",number(stress*fraction)+" MPa",copper),
                     ("MAXIMUM BEND",number(deflection*fraction*1000)+" µm",ice),
                     ("RADIAL MARGIN",number(gap*1000)+" µm",gap < 0 ? Color.red : Color.mint)]
        for (i,item) in cards.enumerated() {
            let x = 18 + 191.0*Double(i)
            box(.init(x:x,y:241,width:181,height:63),8,.white.opacity(0.065))
            label(item.0,x+12,258,11,mute)
            label(item.1,x+12,284,20,item.2)
        }
    }
}

@MainActor struct TransmissionPanel: View {
    @ObservedObject var document: SceneDocument
    let report: MechanicalCalculation.Result
    let inputs: [String:Double]
    let close: () -> Void
    @State private var start: Date?
    @State private var fraction = 1.0
    @State private var compare = false

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            TimelineView(.animation(minimumInterval: 1/30, paused:start == nil)) { context in
                TransmissionDiagram(report:report, fraction:load(at:context.date))
            }
            .clipShape(RoundedRectangle(cornerRadius:12))
            .accessibilityLabel("Shaft deflection and equivalent stress under load")
            HStack {
                Button(start == nil ? "Cycle load" : "Pause",systemImage:start == nil ? "play.fill" : "pause.fill") {
                    if start != nil { fraction = load(at:Date()); start = nil }
                    else { start = Date().addingTimeInterval(-acos(2*fraction-1)*3 / .pi) }
                }
                Slider(value:$fraction,in:0...1).disabled(start != nil).accessibilityLabel("Fraction of input torque")
                Button("Full load") { start = nil; fraction = 1 }
            }
            Text("Blue to orange shows equivalent stress relative to the peak at full load. The slider varies torque only. Results below use full load.")
                .font(.caption).foregroundStyle(.secondary)
            if (report.values["runningMarginMM"] ?? 0) < 0 {
                Label("The deflected shaft crosses the sleeve envelope.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
            if report.values["retainedPreloadN"] == 0 {
                Label("One bearing has no axial preload.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
            DisclosureGroup("Compare shaft diameters in the model",isExpanded:$compare) {
                if compare {
                    TransmissionStudy(document:document,inputs:inputs,close:close).id(inputs)
                }
            }
        }
    }

    private func load(at date: Date) -> Double {
        guard let start else { return fraction }
        return 0.5 + 0.5*cos(date.timeIntervalSince(start) * .pi / 3)
    }
}

@MainActor private struct TransmissionStudy: View {
    typealias Object = MacCadMCP.Object
    @ObservedObject var document: SceneDocument
    let inputs: [String:Double]
    let close: () -> Void
    @State private var shaft = ""
    @State private var sleeve = ""
    @State private var step = 0.01
    @State private var gap = 0.01
    @State private var limit = 120.0
    @State private var rate = 10.0
    @State private var study: DesignStudy?
    @State private var running = false
    @State private var note = ""
    @State private var choices: [Candidate] = []

    struct Candidate: Identifiable {
        let id: Int, diameter: Double, margin: Double, stress: Double, cost: Double
    }

    private var lengths: [String] {
        (document.part.package.manifest.parameters ?? []).filter { $0.kind == .length }.map(\.name)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if lengths.isEmpty {
                Text("Choose a model with named lengths such as Achernar Spindle.")
            } else {
                Text("Rank five diameters around a driving dimension. Use both the specified temperatures and a cold start at full torque. The case inputs below refer to an idealized shaft. Choose the matching model dimensions.")
                    .font(.callout).foregroundStyle(.secondary)
                Form {
                    Picker("Shaft Ø",selection:$shaft) {
                        Text("Choose a parameter").tag("")
                        ForEach(lengths,id:\.self) { Text($0).tag($0) }
                    }
                    Picker("Sleeve Ø",selection:$sleeve) {
                        Text("Use entered bore").tag("")
                        ForEach(lengths.filter { $0 != shaft },id:\.self) { Text($0).tag($0) }
                    }
                    TextField("Step · mm",value:$step,format:.number)
                    TextField("Minimum radial margin · mm",value:$gap,format:.number)
                    TextField("Maximum stress · MPa",value:$limit,format:.number)
                    TextField("Material cost per kg",value:$rate,format:.number)
                }.disabled(study != nil)
                .onChange(of:shaft) { _,name in if name == sleeve { sleeve = "" } }
                Text("Cost uses visible bodies and their saved densities. Check any unsupported dimensions, fits and load assumptions before applying.")
                    .font(.caption).foregroundStyle(.secondary)
                if running {
                    HStack { ProgressView().controlSize(.small); Button("Cancel") { study?.cancel() } }
                } else if study == nil {
                    Button("Compare five sizes") { run() }.disabled(shaft.isEmpty)
                } else {
                    Button("Edit comparison") { study = nil; choices = []; note = "" }
                }
                if !note.isEmpty { Text(note).font(.callout).textSelection(.enabled) }
                if !choices.isEmpty {
                    Grid(alignment:.trailing,horizontalSpacing:12,verticalSpacing:6) {
                        GridRow { Text("Ø mm"); Text("Cost"); Text("µm free"); Text("MPa"); Text("") }
                            .foregroundStyle(.secondary)
                        ForEach(choices) { row in
                            GridRow {
                                Text(StudySheet.number(row.diameter))
                                Text(row.cost.formatted(.number.precision(.significantDigits(1...6))))
                                Text(StudySheet.number(row.margin*1000))
                                Text(StudySheet.number(row.stress))
                                Button("Preview") {
                                    do { try study?.preview(row.id,in:document); close() }
                                    catch { note = error.localizedDescription }
                                }.disabled(row.id == 2)
                            }
                        }
                    }.monospacedDigit()
                }
            }
        }.padding(.top,8).onDisappear { if running { study?.cancel() } }
    }

    private func run() {
        do {
            let part = document.part
            guard let nominal = try part.package.manifest.parameterValues()[shaft]?.value, step > 0,
                  gap >= 0, limit > 0, rate > 0 else { throw MCPFailure("Choose a positive step, stress limit and price. Use a nonnegative margin.") }
            var bound = ["shaftMM":shaft]
            if !sleeve.isEmpty { bound["boreMM"] = sleeve }
            let hot = inputs.filter { bound[$0.key] == nil }
            var cold = hot
            cold["shaftDeltaC"] = 0
            cold["boreDeltaC"] = 0
            let cases: [Object] = [["name":"Operating","inputs":hot],["name":"Cold","inputs":cold]]
            let scenario: Object = ["bindings":bound,"costPerKg":rate,"cases":cases]
            let values = (-2...2).map { nominal + Double($0)*step }
            let constraints: [Object] = [["metric":"runningMarginMM","minimum":gap],["metric":"equivalentMPa","maximum":limit]]
            var args: Object = ["operatingCases":scenario, "axes":[["name":shaft,"values":values] as Object],
                                "objective":"materialCost", "direction":"minimize", "constraints":constraints]
            if part.package.manifest.designRequirements != nil { args["requirements"] = "saved" }
            let run = try DesignStudy(.init(values:args),part:part)
            study = run
            note = ""
            running = true
            run.start(in:document)
            Task {
                await run.task?.value
                running = false
                let result = run.receipt(in:document.part)
                guard result["current"] as? Bool == true else { note = "The model changed. Run a new comparison."; return }
                guard let order = result["rankedIndices"] as? [Int], let rows = result["rows"] as? [Object] else {
                    note = result["error"] as? String ?? "Comparison canceled."
                    return
                }
                choices = order.compactMap { index in
                    guard let metrics = rows[index]["metrics"] as? Object,
                          let margin = metrics["runningMarginMM"] as? Double,
                          let stress = metrics["equivalentMPa"] as? Double,
                          let cost = metrics["materialCost"] as? Double else { return nil }
                    return Candidate(id:index,diameter:values[index],margin:margin,stress:stress,cost:cost)
                }
                note = "\(choices.count) of 5 feasible · lowest material cost first"
                if let rejected = rows.first(where:{ $0["status"] as? String != "feasible" }) {
                    let reason = ((rejected["metrics"] as? Object)?["problems"] as? [String])?.first ?? rejected["error"] as? String
                    if let reason { note += "\nFirst exclusion · " + reason }
                }
            }
        } catch { note = error.localizedDescription }
    }
}
