import SwiftUI
import simd
import MacCadCore
import MacCadSketch

/// MOD-80/83. One comparison sheet for the native editor and MCP image responses.
private struct RoseCard: View {
    let option: RoseWorkshop.Option
    let rank: Int
    let selected: Bool
    var body: some View {
        let p=option.pattern
        VStack(spacing:6) {
            HStack {
                Text("\(rank)   \(option.style)").font(.headline)
                Spacer()
                Image(systemName:option.feasible ? "checkmark.circle.fill":"exclamationmark.triangle.fill")
                    .foregroundStyle(option.feasible ? Color.mint : .orange)
            }
            Canvas { ctx,size in
                let mid=CGPoint(x:size.width/2,y:size.height/2)
                let scale=(min(size.width,size.height)-10)/p.diameter
                let outer=p.diameter*scale/2
                func circle(_ r:Double) -> Path { Path(ellipseIn:.init(x:mid.x-r,y:mid.y-r,width:2*r,height:2*r)) }
                let gold=Gradient(colors:[Color(red:0.72,green:0.37,blue:0.09),.yellow,.white,.orange])
                let brass=GraphicsContext.Shading.linearGradient(gold,startPoint:.zero,endPoint:CGPoint(x:size.width,y:size.height))
                ctx.fill(circle(outer),with:brass)
                ctx.fill(circle(outer-4),with:.color(.init(red:0.025,green:0.11,blue:0.21)))
                ctx.stroke(circle(outer-7),with:brass,lineWidth:0.6)
                for k in 0..<p.lanes {
                    var path=Path()
                    let pts=p.path(k).map { CGPoint(x:mid.x+$0.x*scale,y:mid.y-$0.y*scale) }
                    path.addLines(pts)
                    path.closeSubpath()
                    ctx.stroke(path,with:brass,lineWidth:max(0.7,p.width*scale))
                }
                ctx.stroke(circle(1.5*scale),with:brass,lineWidth:1.5)
            }.frame(minHeight:116)
            Text("\(option.camLobes) lobes   ·   \(p.gearing)× cam   ·   Ø\(option.stockMM, specifier:"%.1f") mm")
            Text(String(format:"%.1f°   ·   %.3f N·m   ·   %.3f mm",option.pressureDegrees,option.torqueNm,option.tipErrorMM))
                .foregroundStyle(.secondary)
        }.foregroundStyle(Color.white).font(.caption.monospacedDigit()).padding(12)
        .background(Color(red:0.07,green:0.105,blue:0.145),in:RoundedRectangle(cornerRadius:13))
        .overlay(RoundedRectangle(cornerRadius:13).stroke(selected ? Color.mint:Color.gray.opacity(0.3),lineWidth:selected ? 2:1))
    }
}

private struct RoseSheet:View {
    let options:[RoseWorkshop.Option]
    let rank:Int
    let select:(Int)->Void
    var body:some View {
        Grid(horizontalSpacing:10,verticalSpacing:10) {
            ForEach(0..<2,id:\.self) { row in
                GridRow {
                    ForEach(0..<3,id:\.self) { col in
                        let i=row*3+col
                        if options.indices.contains(i) {
                            Button { select(i+1) } label: {
                                RoseCard(option:options[i],rank:i+1,selected:i+1==rank)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

struct RoseEngineEditor:View {
    @ObservedObject var document:SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var request=RoseWorkshop.Request()
    @State private var options=[RoseWorkshop.Option]()
    @State private var rank=1
    @State private var message=""
    @State private var busy=false
    private var saved:RoseEngine? { document.part.package.manifest.compoundMotion?.roseEngine }
    private func solve() {
        rank=1
        do {
            options=try RoseWorkshop.options(request)
            if let saved, let index=options.firstIndex(where: { $0.pattern.camRadius == saved.pattern.camRadius }) {
                rank=index+1
            }
            message=""
        }
        catch { options=[];message=error.localizedDescription }
    }
    private func field(_ title:String,_ value:Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title,value:value,format:.number.grouping(.never)).frame(width:64)
        }
    }
    private func apply(_ o:RoseWorkshop.Option, dial:Bool, preview:Bool) {
        let rev=document.part.package.manifest.revision
        busy=true
        Task {
            defer {busy=false}
            do {
                let result=try await RoseWorkshop.install(o,doc:document,revision:rev,preview:preview,dialOnly:dial)
                if preview { message=String(format:"Solid checked   ·   %.3f mm³ removed   ·   %.3f mm³ remaining",result.removedMM3,result.finishedMM3) }
                else { dismiss() }
            } catch { message=error.localizedDescription }
        }
    }
    private var controls:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Finished dial").font(.headline)
            Stepper("\(request.petals) petals",value:$request.petals,in:3...24)
            Stepper("\(request.lanes) tracks",value:$request.lanes,in:1...5)
            field("Diameter (mm)",$request.diameterMM)
            field("Amplitude (mm)",$request.amplitudeMM)
            field("Tool width (mm)",$request.widthMM)
            field("Cut depth (mm)",$request.depthMM)
            Divider()
            Text("Drive limits").font(.headline)
            Picker("Cam speed",selection:$request.gearing) {
                Text("Automatic").tag(0)
                ForEach(1...3,id:\.self) { Text("\($0)× spindle").tag($0) }
            }
            field("Cam stock Ø (mm)",$request.stockLimitMM)
            field("Resisting force (N)",$request.loadN)
            field("Torque (N·m)",$request.torqueLimitNm)
            field("Pressure (°)",$request.pressureLimit)
            Picker("Rank by",selection:$request.objective) {
                ForEach(RoseWorkshop.Goal.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Text("Compare pressure angle, ideal torque and sampled tip error. Check the selected cut in the solid kernel.").font(.caption).foregroundStyle(.secondary)
        }.textFieldStyle(.roundedBorder)
    }
    var body:some View {
        VStack(spacing:12) {
            HStack {
                Label("Rose Engine",systemImage:"dial.medium").font(.title2.bold())
                Spacer()
                if let p=saved?.pattern { Text("Installed   ·   \(p.petals) petals   ·   \(p.lanes) tracks") }
                Button("Done") {dismiss()}.keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack(spacing:16) {
                ScrollView {controls}.frame(width:235)
                Divider()
                RoseSheet(options:options,rank:rank) { rank=$0; message="" }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
            if options.indices.contains(rank-1) {
                let o=options[rank-1]
                HStack {
                    Text(o.warnings.first ?? String(format:"Minimum web %.2f mm   ·   %.2f mm³ cut",o.webMM,o.pattern.removedVolume(through:360)))
                    Spacer()
                    Button("Check solid") { apply(o,dial:false,preview:true) }
                    if saved == nil {Button("Dial only") {apply(o,dial:true,preview:false)}}
                    Button(saved==nil ? "Build drive":"Replace cartridge") { apply(o,dial:false,preview:false) }
                        .buttonStyle(.borderedProminent)
                }.disabled(!o.feasible)
            }
        }.padding(18).frame(minWidth:970,idealWidth:1000,minHeight:660,idealHeight:700)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            if let p=saved?.pattern {
                request.petals=p.petals; request.lanes=p.lanes; request.gearing=p.gearing
                request.amplitudeMM=p.amplitude; request.diameterMM=p.diameter
                request.widthMM=p.width; request.depthMM=p.depth
            }
            solve()
        }.onChange(of:request) { _,_ in solve() }
    }
}

extension MacCadMCP {
    static let roseEngineTool=tool("rose_engine","""
        Compare six rose-engine mechanisms for a target dial. analyze returns ranked trials, compare adds a PNG of the six projected designs.
        rank is one-based. Keep inputs fixed when selecting a rank. Existing drives supply omitted pattern dimensions.
        Changing petals resets gearing to automatic unless specified. Depth-only preview or update keeps the installed style. Cam turns per spindle turn: gearing=0 automatic, or 1–3 dividing petals.
        Ideal torque uses loadN both at the stylus and at the cutter, excludes friction. Stock limit is the rosette diameter.
        preview checks the selected drive in the solid kernel. build creates a working drive in a blank part, dial creates only the finished
        workpiece, update recuts a saved machine in place. inspect reads the installed pattern. trace accepts degrees and returns the groove
        centerlines, current stock loss and headstock travel. Use compound_motion show or play and export_animation for live material removal.
        """,["action":choice(["analyze","compare","preview","build","dial","update","inspect","trace"]),
             "revision":integer,"rank":intRange(1...6),"petals":intRange(3...24),"lanes":intRange(1...5),
             "gearing":intRange(0...3),"diameterMM":range(20...90),"amplitudeMM":range(0.1...6),
             "widthMM":range(0.08...1.5),"depthMM":range(0.02...1.5),"loadN":range(0.1...100),
             "torqueLimitNm":range(0.001...100),"pressureLimit":range(1...89),"stockLimitMM":range(20...200),
             "objective":choice(RoseWorkshop.Goal.self),"degrees":range(-360...360)],requiring:["revision","action"])

    func roseEngine(_ args:Arguments,in doc:SceneDocument) async throws -> (Object,[Data]) {
        try requireRevision(args,in:doc)
        let m=doc.part.package.manifest
        let action:String=try args.required("action")
        if action=="inspect" || action=="trace" {
            guard let engine=m.compoundMotion?.roseEngine,
                  !args.hasAny(["rank","petals","lanes","gearing","diameterMM","amplitudeMM","widthMM","depthMM","loadN","torqueLimitNm","pressureLimit","stockLimitMM","objective"]),
                  action=="trace" || !args.has("degrees") else { throw MCPFailure("Inspect a saved machine without design inputs. Only trace accepts degrees.") }
            let p=engine.pattern
            var out:Object=["revision":m.revision,"pattern":try json(p),"camID":engine.cam.description,"dialID":engine.dial.description]
            if action=="trace" {
                let angle:Double=try args.optional("degrees") ?? 360
                guard (-360...360).contains(angle) else { throw MCPFailure("Trace one turn between −360° and 360°.") }
                let steps=abs(angle)*Double(p.steps)/360
                let count=Int(steps)
                var paths=[[[Double]]]()
                for k in 0..<p.lanes {
                    let points=p.path(k)
                    var path=[[Double]]()
                    for i in 0...count {
                        let v=points[(angle<0 ? p.steps-i:i)%p.steps]
                        path.append([v.x,v.y])
                    }
                    if steps > Double(count) {
                        let i=(angle<0 ? p.steps-count:count)%p.steps
                        let a=points[i], b=points[(i+(angle<0 ? p.steps-1:1))%p.steps]
                        let t=p.fraction(steps-Double(count),from:simd_length(a),to:simd_length(b))
                        let tip=a+(b-a)*t
                        path.append([tip.x,tip.y])
                    }
                    paths.append(path)
                }
                out["pathsMM"]=paths
                out["degrees"]=angle
                out["travelMM"]=p.travel(angle)
                out["removedMM3"]=p.removedVolume(through:angle)
                out["remainingMM3"]=Double.pi*(p.diameter*p.diameter/4-2.25)*3-p.removedVolume(through:angle)
            }
            return (out,[])
        }
        guard !args.has("degrees") else { throw MCPFailure("Only trace accepts an angle.") }
        var r=RoseWorkshop.Request()
        let installed = m.compoundMotion?.roseEngine?.pattern
        if let p=installed {
            r.petals=p.petals; r.lanes=p.lanes
            r.diameterMM=p.diameter; r.amplitudeMM=p.amplitude
            r.widthMM=p.width; r.depthMM=p.depth
            if !args.has("petals") { r.gearing=p.gearing }
        }
        r.petals=try args.optional("petals") ?? r.petals
        r.lanes=try args.optional("lanes") ?? r.lanes
        r.gearing=try args.optional("gearing") ?? r.gearing
        r.diameterMM=try args.optional("diameterMM") ?? r.diameterMM
        r.amplitudeMM=try args.optional("amplitudeMM") ?? r.amplitudeMM
        r.widthMM=try args.optional("widthMM") ?? r.widthMM
        r.depthMM=try args.optional("depthMM") ?? r.depthMM
        r.loadN=try args.optional("loadN") ?? r.loadN
        r.torqueLimitNm=try args.optional("torqueLimitNm") ?? r.torqueLimitNm
        r.pressureLimit=try args.optional("pressureLimit") ?? r.pressureLimit
        r.stockLimitMM=try args.optional("stockLimitMM") ?? r.stockLimitMM
        r.objective=try args.optional("objective") ?? r.objective
        let request=r
        let list=try await Self.runDetached { try RoseWorkshop.options(request) }
        try requireRevision(args,in:doc)
        let savedIndex = list.firstIndex { $0.pattern.camRadius == installed?.camRadius }
        let keepStyle = (action=="preview" || action=="update") && !args.hasAny(["objective","petals","gearing","lanes","diameterMM","amplitudeMM","widthMM","stockLimitMM","pressureLimit","loadN","torqueLimitNm"])
        let rank:Int=try args.optional("rank") ?? (keepStyle ? (savedIndex ?? 0)+1 : 1)
        guard (1...list.count).contains(rank) else { throw MCPFailure("Choose a rank from 1 to 6.") }
        var out:Object=["rank":rank,"candidates":try json(list),"feasible":list[rank-1].feasible,"revision":m.revision]
        if action=="analyze" {return (out,[])}
        if action=="compare" {
            let sheet=RoseSheet(options:list,rank:rank,select:{_ in}).padding(16).frame(width:1080,height:760)
                .background(Color.black).environment(\.colorScheme,.dark)
            let renderer=ImageRenderer(content:sheet)
            guard let image=renderer.cgImage,let png=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
                throw MCPFailure("Could not render comparison.")
            }
            return (out,[png])
        }
        guard action=="preview" || (action=="build" || action=="dial") && m.features.isEmpty ||
                action=="update" && m.compoundMotion?.roseEngine != nil else {
            throw MCPFailure("Build in a blank part or update an existing rose engine.")
        }
        let result=try await RoseWorkshop.install(list[rank-1],doc:doc,revision:m.revision,preview:action=="preview",dialOnly:action=="dial")
        out["result"]=try json(result)
        out["revision"]=doc.part.package.manifest.revision
        return (out,[])
    }
}
