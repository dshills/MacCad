import simd
import SwiftUI
import MacCadCore
import UniformTypeIdentifiers

struct PenTrailOverlay:View {
    @ObservedObject var camera:ViewportCamera
    let bank:WritingBank
    let angle:Double
    var body:some View {
        let lens=camera.value
        Canvas { ctx, size in
            guard size.height > 1, size.width > 1 else { return }
            let matrix=lens.matrix(aspect:Float(size.width/size.height),relativeTo:lens.center)
            let t=min(360,max(-360,angle))
            var trace=Path()
            for line in WritingMachine.ink(bank,through:t) {
                var started=false
                for p in line {
                    guard let q=lens.screenPoint(.init(p.x,p.y,WritingBank.paperZ+0.02),matrix:matrix,size:size) else { started=false; continue }
                    if started { trace.addLine(to:q) } else { trace.move(to:q); started=true }
                }
            }
            ctx.stroke(trace,with:.color(Color(red:0.06,green:0.18,blue:0.43)),style:.init(lineWidth:1.9,lineCap:.round,lineJoin:.round))
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct InkFile:FileDocument {
    static var readableContentTypes:[UTType] { [.svg] }
    var contents:Data
    init(_ value:String) { contents=Data(value.utf8) }
    init(configuration:ReadConfiguration) throws { contents=configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:contents) }
}

struct WritingMachineEditor:View {
    typealias P = SIMD2<Double>
    @ObservedObject var document:SceneDocument
    @Environment(\.dismiss) private var dismiss
    private enum Source:String, CaseIterable { case butterfly="Butterfly", type="Text", hand="Draw", svg="SVG" }
    @State private var source=Source.butterfly
    @State private var text="LUNA"
    @State private var svg="M0 16 L16 0 L32 16 L48 0 L64 16"
    @State private var request=WritingMachine.Request()
    @State private var choices=[WritingMachine.Design]()
    @State private var hand=PenArtwork.Lines()
    @State private var stroke=[P]()
    @State private var rank=0
    @State private var phase=285.0
    @State private var message=""
    @State private var busy=false
    @State private var export=false
    @State private var installed=false
    private var bank:WritingBank? { document.part.package.manifest.compoundMotion?.writingBank }
    private var active:WritingMachine.Design? { choices.indices.contains(rank) ? choices[rank]:nil }
    private func search() {
        do {
            var r=request
            switch source {
            case .butterfly: break
            case .type: r.lines=try PenArtwork.lettering(text)
            case .svg: r.lines=try PenArtwork.svg(svg)
            case .hand: r.lines=hand
            }
            choices=try WritingMachine.solve(r)
            rank=0; message=""
        } catch { choices=[]; message=error.localizedDescription }
    }
    private func build(_ design:WritingMachine.Design) {
        busy=true
        let rev=document.part.package.manifest.revision
        Task {
            defer { busy=false }
            do {
                try await WritingMachine.install(design,in:document,revision:rev,preview:false)
                dismiss()
            } catch { message=error.localizedDescription }
        }
    }
    private func field(_ name:String,_ v:Binding<Double>) -> some View {
        HStack {
            Text(name)
            Spacer()
            TextField(name,value:v,format:.number.grouping(.never)).frame(width:72)
        }
    }
    private var settings:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Artwork").font(.headline)
            Picker("Drawing",selection:$source) {
                ForEach(Source.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            switch source {
            case .type: TextField("Letters and digits",text:$text)
            case .svg: TextEditor(text:$svg).font(.system(.caption,design:.monospaced)).frame(height:85)
            case .hand:
                Text("Draw on the sheet. Lift to start a new stroke.")
                HStack {
                    Button("Undo stroke") { hand.removeLast() }.disabled(hand.isEmpty)
                    Button("Clear") { hand=[] }
                }
            case .butterfly: Text("A butterfly in eight strokes, drawn in one turn.").foregroundStyle(.secondary)
            }
            Divider()
            field("Longest side (mm)",$request.width)
            Picker("Samples",selection:$request.samples) {
                ForEach([120,240,360,480,720],id:\.self) { Text(String($0)).tag($0) }
            }
            field("Output load (N)",$request.force)
            field("Torque limit (Nm)",$request.torqueLimit)
            field("Pressure limit (°)",$request.pressureLimit)
            field("Bed width (mm)",$request.bed)
            if bank == nil {
                Toggle("Compact base · 4 M3 holes",isOn:$request.compactM3)
            }
            Text(request.compactM3 ? "Includes the 176 × 214 mm base with 3 mm margins. Torque assumes ideal levers." : "Bed fit covers each cam plus margins. Torque assumes an ideal lever and equal loads. Verify friction and inertia separately.").font(.caption).foregroundStyle(.secondary)
            Spacer()
        }.textFieldStyle(.roundedBorder)
    }
    private func alternatives(_ d:WritingMachine.Design) -> some View {
        HStack(spacing:10) {
            ForEach(choices.indices,id:\.self) { i in
                let c=choices[i].choice
                Button { rank=i } label:{
                    VStack(alignment:.leading,spacing:5) {
                        Text("Ø \(c.diameterMM,specifier:"%.1f") mm  ·  \(Int(c.gain))×").bold()
                        Text("\(c.pressureDegrees,specifier:"%.1f")°   \(c.peakTorqueNm,specifier:"%.3f") Nm").monospacedDigit()
                        Text(c.warnings.isEmpty ? "Within limits":"Outside limits").foregroundStyle(c.warnings.isEmpty ? Color.teal:.orange)
                    }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
                    .background(Color.accentColor.opacity(i==rank ? 0.12:0.025),in:RoundedRectangle(cornerRadius:10))
                    .overlay(RoundedRectangle(cornerRadius:10).stroke(i==rank ? Color.accentColor:.secondary.opacity(0.3)))
                }.buttonStyle(.plain)
            }
        }
    }
    private var paper:some View {
        Canvas { ctx,size in
            let unit=min(size.width/100,size.height/64)
            func map(_ v:P) -> CGPoint { .init(x:size.width/2+unit*v.x,y:size.height/2-unit*v.y) }
            func strokeLines(_ paths:PenArtwork.Lines, color:Color) {
                for line in paths {
                    var p=Path()
                    for (i,v) in line.enumerated() {
                        if i==0 { p.move(to:map(v)) } else { p.addLine(to:map(v)) }
                    }
                    ctx.stroke(p,with:.color(color),style:.init(lineWidth:2,lineCap:.round,lineJoin:.round))
                }
            }
            let ink=Color(red:0.08,green:0.2,blue:0.4)
            if source == .hand && !installed {
                for line in hand+[stroke] {
                    var p=Path()
                    for (i,v) in line.enumerated() {
                        let q=CGPoint(x:v.x,y:-v.y)
                        if i==0 { p.move(to:q) } else { p.addLine(to:q) }
                    }
                    ctx.stroke(p,with:.color(ink),lineWidth:2)
                }
            } else if installed, let bank {
                strokeLines(WritingMachine.ink(bank,through:phase).map { $0.map { $0+P(0,102) } },color:ink)
            } else if let d=active {
                let n=d.route.count
                var p=Path(), on=false
                for i in 0...n {
                    let v=d.route[i%n], q=map(P(v.x,v.y))
                    if on && v.z < -1.999 { p.addLine(to:q) } else { p.move(to:q) }
                    on=v.z < -1.999
                    if i == Int(phase/360*Double(n)) {
                        ctx.stroke(p,with:.color(ink),style:.init(lineWidth:2.5,lineCap:.round))
                    }
                }
                ctx.stroke(p,with:.color(ink.opacity(0.22)),lineWidth:2)
            }
            if let d=active {
                var p=P.zero
                for i in 0..<2 {
                    let v=WritingBank.radius(d.rims[i],axis:i,degrees:phase)
                    p[i]=(v-d.choice.radiusMM)*d.choice.gain
                }
                if installed,let bank { let v=bank.position(phase);p=P(v.x,v.y+102) }
                if source != .hand || installed {
                    let q=map(p)
                    ctx.fill(Path(ellipseIn:CGRect(x:q.x-5,y:q.y-5,width:10,height:10)),with:.color(.orange))
                }
            }
        }.background(Color(red:0.98,green:0.95,blue:0.87),in:RoundedRectangle(cornerRadius:12))
        .contentShape(Rectangle()).gesture(DragGesture(minimumDistance:1).onChanged { event in
            guard source == .hand && !installed else { return }
            let p=P(event.location.x,-event.location.y)
            if stroke.last.map({simd_distance(p,$0)>1.5}) ?? true { stroke.append(p) }
        }.onEnded { _ in if stroke.count>1 { hand.append(stroke) }; stroke=[] })
    }
    var body:some View {
        VStack(spacing:14) {
            HStack {
                Label("Writing Machine",systemImage:"pencil.and.scribble").font(.title2.bold())
                Spacer()
                if let bank {
                    Toggle("Installed ink",isOn:$installed).toggleStyle(.switch)
                    Button("Export ink…") { export=true }
                        .fileExporter(isPresented:$export,document:InkFile(WritingMachine.svg(WritingMachine.ink(bank))),contentType:.svg,defaultFilename:"Ink") { result in
                            if case .failure(let e)=result { message=e.localizedDescription }
                        }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack(spacing:20) {
                ScrollView { settings }.frame(width:285).disabled(installed)
                Divider()
                VStack {
                    paper
                    HStack {
                        Text("Crank")
                        Slider(value:$phase,in:0...360)
                        Text("\(phase,specifier:"%.1f")°").monospacedDigit().frame(width:56)
                    }
                    if !installed,let d=active {
                        alternatives(d)
                        Text(d.choice.warnings.first ?? "Sampled mid-edge deviation \(String(format:"%.3f",d.choice.chordErrorMM)) mm per axis").font(.caption)
                    }
                }
            }
            Divider()
            HStack {
                Text(message).foregroundStyle(.orange).lineLimit(3)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if !installed,let d=active {
                    Button(bank==nil ? "Build machine":"Replace cartridge") { build(d) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!d.choice.warnings.isEmpty || (bank==nil && !document.part.package.manifest.features.isEmpty))
                }
            }
        }.padding(20).frame(minWidth:870,idealWidth:980,minHeight:600,idealHeight:680).disabled(busy)
        .interactiveDismissDisabled(busy)
        .onAppear { installed=bank != nil; search() }
        .onChange(of:source) { _,_ in search() }
        .onChange(of:request) { _,_ in search() }
        .onChange(of:text) { _,_ in search() }
        .onChange(of:svg) { _,_ in search() }
        .onChange(of:hand) { _,_ in search() }
    }
}
