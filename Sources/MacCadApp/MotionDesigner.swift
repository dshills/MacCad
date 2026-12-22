import MacCadCore
import MacCadSketch
import SwiftUI
import simd

extension MacCadMCP {
    static let motionDesignerTool = tool("motion_designer", """
        Fit a closed planar pen path in mm or a line out and back (two points). Points are ordered and
        resampled by distance, not time. Compare crank-slider, four-bar and six-bar solutions. No rank
        searches only. Repeat the inputs with buildRank (one-based) in an empty part. preview:true
        dry-runs the geometry. Pass maxErrorMM to block a build outside the peak tolerance. detailRank
        includes every sample and rod pose for that candidate. Bounds cover sampled link centerlines,
        advantage is ideal velocity ratio, not a load rating. Use linkage to replay a built design.
        """, ["revision": integer, "path": array(xy, min: 2, max: 512),
              "plane": choice(DatumPlane.self), "objective": choice(MotionSynthesis.Objective.self),
              "families": array(choice(MotionSynthesis.Family.self), min: 1, max: 3, unique: true),
              "rpm": range(0.1...6000), "samples": integer, "maxSpanMM": range(1...10000),
              "minTransmissionDegrees": range(1...85), "maxErrorMM": range(0...100000),
              "detailRank": integer, "buildRank": integer, "preview": boolean],
        requiring: ["revision", "path"])

    func motionDesigner(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let revision = doc.part.package.manifest.revision
        var input = MotionSynthesis.Request()
        input.path = try args.required("path")
        input.plane = try args.optional("plane") ?? input.plane
        input.rpm = try args.optional("rpm") ?? input.rpm
        input.samples = try args.optional("samples") ?? input.samples
        input.objective = try args.optional("objective") ?? input.objective
        input.families = try args.optional("families") ?? input.families
        input.maxSpanMM = try args.optional("maxSpanMM") ?? input.maxSpanMM
        input.minTransmissionDegrees = try args.optional("minTransmissionDegrees") ?? input.minTransmissionDegrees
        let rank: Int? = try args.optional("buildRank")
        let detail: Int? = try args.optional("detailRank")
        let tolerance: Double? = try args.optional("maxErrorMM")
        let preview = try args.optional("preview") ?? false
        guard rank != nil || !args.has("preview") else { throw MCPFailure("Choose a buildRank to preview.") }
        let report = try await Self.runDetached { [input] in try MotionSynthesis.analyze(input) }
        try requireRevision(args, in: doc)
        let choices = report.candidates
        for index in [rank, detail].compactMap({ $0 }) {
            guard index >= 1, index <= choices.count else {
                throw MCPFailure("Choose an available mechanism rank. " + report.diagnostics.joined(separator: " "))
            }
        }
        var rows = [Object]()
        for (i,d) in choices.enumerated() {
            guard var row = try json(d) as? Object else { throw MCPFailure("Cannot encode mechanism.") }
            if i + 1 != detail { row.removeValue(forKey: "frames") }
            row["rank"] = i+1
            if let tolerance { row["withinTolerance"] = d.maxErrorMM <= tolerance }
            rows.append(row)
        }
        if let rank {
            let design = choices[rank-1]
            if let tolerance, design.maxErrorMM > tolerance {
                throw MCPFailure("Peak path error \(design.maxErrorMM) mm exceeds \(tolerance) mm. Change the target or search limits.")
            }
            try await MotionSynthesis.install(design, in: doc, revision: revision, preview: preview)
        }
        return ["revision": doc.part.package.manifest.revision, "request": try json(input), "candidates": rows,
                "diagnostics": report.diagnostics, "preview": preview, "built": rank != nil && !preview]
    }
}

struct MotionDesigner: View {
    typealias Solver = MotionSynthesis
    typealias P = SIMD2<Double>
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var input = Solver.Request()
    @State private var report: Solver.Report?
    @State private var rank = 0
    @State private var step = 0.0
    @State private var playing = false
    @State private var editing = false
    @State private var busy = false
    @State private var issue = ""
    @State private var width = 160.0
    @State private var sketch = [P]()
    @State private var screenLimit = false
    @State private var tolerance = 3.0
    @State private var metric = Metric.error
    @State private var generation = 0

    private enum Metric: String, CaseIterable {
        case error = "Path error", speed = "Speed", acceleration = "Acceleration", angle = "Transmission"
        var unit: String { switch self { case .error: "mm"; case .speed: "mm/s"; case .acceleration: "mm/s²"; case .angle: "°" } }
        func value(_ f: Solver.Frame) -> Double {
            switch self {
            case .error: simd_distance(f.point, f.target)
            case .speed: simd_length(f.velocity)
            case .acceleration: simd_length(f.acceleration)
            case .angle: f.transmissionDegrees
            }
        }
    }
    private var options: [Solver.Design] { report?.candidates ?? [] }
    private var best: Solver.Design? { options.indices.contains(rank) ? options[rank] : nil }
    private var blank: Bool { document.part.package.manifest.features.isEmpty }
    private let mint = Color(red: 0.32, green: 0.95, blue: 0.78)
    private let gold = Color(red: 1, green: 0.71, blue: 0.3)
    private func search() {
        guard !busy else { return }
        busy = true
        playing = false
        editing = false
        issue = ""
        let request = input
        let ticket = generation
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached { try Solver.analyze(request) }.value
                guard ticket == generation, request == input else { return }
                report = result
                rank = 0
                step = 0
            } catch { issue = error.localizedDescription }
        }
    }
    private func build(_ d: Solver.Design) {
        busy = true
        playing = false
        let revision = document.part.package.manifest.revision
        Task {
            defer { busy = false }
            do {
                try await Solver.install(d, in: document, revision: revision, preview: false)
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Target path").font(.headline)
            HStack {
                Button("Draw", systemImage: "pencil.tip") { editing = true; playing = false; sketch = [] }
                Menu("Presets") {
                    Button("Leaf") { input.path = Solver.Request().path; editing = false }
                    Button("Straight stroke") { input.path = [P(-35,0), P(35,0)]; editing = false }
                    Button("Ellipse") {
                        input.path = (0..<48).map { i in
                            let a = Double(i) * .pi / 24
                            return P(36*cos(a), 18*sin(a))
                        }
                        editing = false
                    }
                }
            }
            Picker("Plane", selection: $input.plane) {
                ForEach(DatumPlane.allCases, id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if editing {
                Picker("Width", selection: $width) {
                    ForEach([80.0,160,320,640,1280],id:\.self) { Text("\(Int($0)) mm").tag($0) }
                }
                Button("Cancel drawing") { editing = false; sketch = [] }
            }
            Divider()
            ForEach(Solver.Family.allCases, id:\.self) { family in
                Toggle(family.title, isOn: Binding(get: { input.families.contains(family) }, set: { enabled in
                    if enabled { input.families.append(family) } else { input.families.removeAll { $0 == family } }
                })).disabled(input.families == [family])
            }
            Picker("Rank by",selection:$input.objective) {
                ForEach(Solver.Objective.allCases,id:\.self) { Text($0.title).tag($0) }
            }
            Grid(alignment: .leading, verticalSpacing: 9) {
                field("Max span (mm)", $input.maxSpanMM)
                field("Min angle (°)", $input.minTransmissionDegrees)
                field("Speed (rpm)", $input.rpm)
                GridRow {
                    Toggle("Max error (mm)", isOn: $screenLimit)
                    TextField("Peak error", value: $tolerance, format: .number).disabled(!screenLimit)
                }
            }.textFieldStyle(.roundedBorder)
            Picker("Samples",selection:$input.samples) {
                ForEach([36,72,144,360],id:\.self) { Text(String($0)).tag($0) }
            }
            Button(action:search) {
                Text(busy ? "Working…" : "Find mechanisms").frame(maxWidth:.infinity)
            }.buttonStyle(.borderedProminent).disabled(editing)
            if let report {
                ForEach(report.diagnostics.indices,id:\.self) { i in
                    Text(report.diagnostics[i]).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        }.padding(18)
    }
    private func field(_ name:String, _ value:Binding<Double>) -> some View {
        GridRow {
            Text(name)
            TextField(name, value:value, format:.number).frame(width:74)
        }
    }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Label("Motion Designer",systemImage:"point.topleft.down.to.point.bottomright.curvepath").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(15)
            Divider()
            HStack(spacing:0) {
                ScrollView { settings }.frame(width:261)
                Divider()
                VStack(spacing:11) {
                    if !editing, !options.isEmpty {
                        HStack {
                            ForEach(options.indices,id:\.self) { i in
                                let d = options[i]
                                Button {
                                    playing = false
                                    rank = i
                                } label: {
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(d.family.title).font(.headline)
                                        Text("\(d.linkCount) links · \(d.rmsErrorMM,specifier:"%.2f") mm RMS").font(.caption)
                                    }.frame(maxWidth:.infinity,alignment:.leading).padding(9)
                                        .background(rank == i ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.06),in:RoundedRectangle(cornerRadius:8))
                                        .overlay(RoundedRectangle(cornerRadius:8).stroke(rank == i ? Color.accentColor : .clear))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    board
                    if !editing, let d = best {
                        controls(d)
                    } else {
                        Text(editing ? "Drag to sketch a loop. Release to close the path, then find mechanisms." : "Draw or choose a target and select Find mechanisms.")
                    }
                }.padding(15)
            }.disabled(busy)
            Divider()
            HStack {
                Text(blank ? "Sampled centerlines · Check solid clearance and loads separately." : "Open a new, empty part to build this mechanism.").foregroundStyle(.secondary)
                Spacer()
                if !editing, let d = best {
                    let blocked = screenLimit && (!(0...100000).contains(tolerance) || d.maxErrorMM > tolerance)
                    if blocked { Text("Outside tolerance").foregroundStyle(.orange) }
                    Button("Build mechanism") { build(d) }.buttonStyle(.borderedProminent).disabled(!blank || busy || blocked)
                }
            }.padding(13)
        }
        .frame(minWidth:860,idealWidth:950,minHeight:590,idealHeight:680)
        .onAppear { if report == nil { search() } }
        .interactiveDismissDisabled(busy)
        .onChange(of: input) { _,_ in generation += 1; report = nil; playing = false; issue = "" }
        .task(id:playing) {
            guard playing, let d = best else { return }
            let start = Date(), origin = step
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(32))
                guard !Task.isCancelled else { return }
                let n = Double(d.frames.count)
                step = (origin + n * max(0,Date().timeIntervalSince(start)) * d.rpm / 60).truncatingRemainder(dividingBy:n)
            }
        }
    }


    private var board: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let design = editing ? nil : best
            let center = design.map { ($0.minimum + $0.maximum) / 2 } ?? .zero
            let scale = editing ? size.width / width : boardScale(size, design, center)
            let pts = editing ? sketch : input.path
            Canvas { ctx, rect in
                func screen(_ p:P) -> CGPoint {
                    CGPoint(x:rect.width/2 + (p.x-center.x)*scale, y:rect.height/2 - (p.y-center.y)*scale)
                }
                let grid = max(12, min(scale * 10, 96))
                for i in 0...Int(rect.width/grid) {
                    for j in 0...Int(rect.height/grid) {
                        let dot = CGRect(x: Double(i)*grid,y:Double(j)*grid,width:1.6,height:1.6)
                        ctx.fill(Path(ellipseIn:dot),with:.color(.white.opacity(0.15)))
                    }
                }
                func curve(_ points:[P], _ color:Color, _ weight:Double, _ dash:[CGFloat] = []) {
                    guard !points.isEmpty else { return }
                    var p = Path()
                    p.addLines(points.map(screen))
                    ctx.stroke(p,with:.color(color),style:StrokeStyle(lineWidth:weight,lineCap:.round,lineJoin:.round,dash:dash))
                }
                func dot(_ p:P, _ size:Double, _ color:Color) {
                    ctx.fill(.circle(center:screen(p),radius:size),with:.color(color))
                }
                if let d = design {
                    let f = d.frames[max(0,min(d.frames.count-1,Int(step)))]
                    let box = CGRect(origin:screen(P(d.minimum.x,d.maximum.y)),
                                     size:CGSize(width:(d.maximum.x-d.minimum.x)*scale,height:(d.maximum.y-d.minimum.y)*scale))
                    ctx.stroke(Path(box),with:.color(.white.opacity(0.22)),style:.init(lineWidth:1,dash:[3,4]))
                    for (i,link) in f.links.enumerated() {
                        let color = link.fixed ? Color.gray : [Color.cyan, .orange, .purple, .pink, .blue, .yellow][i%6]
                        curve([link.start,link.end],.black.opacity(0.7),12)
                        curve([link.start,link.end],color.opacity(0.84),9)
                        curve([link.start,link.end],.white.opacity(0.25),1)
                    }
                    for link in f.links {
                        for pin in [link.start,link.end] {
                            dot(pin,5.5,.white); dot(pin,3,.black)
                        }
                    }
                    let trace = d.frames.map(\.point) + [d.frames[0].point]
                    curve(trace,mint.opacity(0.14),9)
                    curve(trace,mint,2.5)
                    curve([f.point,f.target],.pink,2)
                    dot(f.point,6,mint); dot(f.point,3,.black)
                    dot(f.target,4,gold)
                }
                curve(pts + (editing ? [] : Array(pts.prefix(1))),gold,2,editing ? [] : [5,4])
            }
            .overlay(alignment:.topLeading) {
                HStack(spacing:14) {
                    Label(editing ? "Draw · \(Int(width)) mm wide" : "Target",systemImage:"pencil").foregroundStyle(gold)
                    if design != nil { Label("Trace",systemImage:"scribble").foregroundStyle(mint) }
                }.font(.caption.bold()).padding(11)
            }
            .background(LinearGradient(colors:[Color(red:0.07,green:0.13,blue:0.21),Color(red:0.028,green:0.052,blue:0.1)],startPoint:.topLeading,endPoint:.bottomTrailing))
            .clipShape(RoundedRectangle(cornerRadius:12))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:1).onChanged { event in
                guard editing, size.width > 0 else { return }
                let p = P(min(size.width,max(0,event.location.x))-size.width/2,
                          size.height/2-min(size.height,max(0,event.location.y))) / scale
                if sketch.count < 512, sketch.last.map({simd_distance($0,p)*scale > 3}) ?? true {
                    sketch.append(p)
                }
            }.onEnded { _ in
                guard editing else { return }
                if sketch.count >= 2 { input.path = sketch; editing = false }
                sketch = []
            })
            .accessibilityLabel("Target in amber, fitted path in mint. Choose a preset or drag to sketch.")
        }.frame(minHeight:180)
    }

    private func boardScale(_ rect:CGSize, _ d:Solver.Design?, _ center:P) -> Double {
        var span = P(1,1)
        for point in input.path + [d?.minimum ?? center,d?.maximum ?? center] {
            span = simd_max(span,abs(point-center))
        }
        return max(0.00001, min(rect.width/span.x,rect.height/span.y) * 0.407)
    }

    @ViewBuilder private func controls(_ d:Solver.Design) -> some View {
        let n = d.frames.count
        let index = max(0,min(n-1,Int(step)))
        let f = d.frames[index]
        HStack {
            Button { playing.toggle() } label: {
                Image(systemName:playing ? "pause.fill" : "play.fill")
            }.accessibilityLabel(playing ? "Pause" : "Play")
            Slider(value:$step,in:0...Double(n-1),step:1) { Text("Input angle") } onEditingChanged: { _ in playing = false }
                .labelsHidden()
            Text("\(f.degrees,specifier:"%.1f")°").monospacedDigit().frame(width:59)
            Button("Peak error") { step = Double(d.frames.indices.max { Metric.error.value(d.frames[$0]) < Metric.error.value(d.frames[$1]) } ?? 0); playing = false }
        }
        HStack {
            Picker("Plot", selection:$metric) {
                ForEach(Metric.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width:134)
            SignalChart(values:d.frames.map(metric.value), index:index, color:.teal)
                .frame(height:43)
            Text("\(metric.value(f),specifier:"%.2f") \(metric.unit)").monospacedDigit().frame(minWidth:100,alignment:.trailing)
        }
        HStack {
            Text("Peak \(d.maxErrorMM,specifier:"%.2f") mm")
            Spacer()
            Text("Span \(d.spanMM,specifier:"%.1f") mm")
            Spacer()
            Text("Min angle \(d.minTransmissionDegrees,specifier:"%.1f")°")
            Spacer()
            Text("Leverage " + (f.advantage.map { String(format:"%.2f×",$0) } ?? "—"))
                .help("Ideal speed ratio at the tracer, undefined at zero speed")
        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}

struct SignalChart: View {
    let values: [Double]
    let index: Int
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1, let lo = values.min(), let hi = values.max() else { return }
            let span = max(1e-10,hi-lo)
            let points = values.enumerated().map { i, y in
                CGPoint(x:4 + Double(i) * (size.width-8)/Double(values.count-1),y:size.height-4-(y-lo)*(size.height-8)/span)
            }
            var p = Path()
            p.addLines(points)
            ctx.stroke(p,with:.color(color),lineWidth:1.8)
            if points.indices.contains(index) {
                let pt = points[index]
                ctx.strokeLine(CGPoint(x:pt.x,y:0),CGPoint(x:pt.x,y:size.height),color:.secondary,width:1)
                ctx.fill(.circle(center:pt,radius:3.5),with:.color(color))
            }
        }.background(Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:5))
    }
}
