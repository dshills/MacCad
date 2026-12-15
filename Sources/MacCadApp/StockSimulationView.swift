import SwiftUI

struct StockSimulationFrame: View {
    let simulation: StockSimulation
    let state: StockSimulation.State
    private var step: StockSimulation.Step {
        simulation.steps.first { $0.id == state.operationID } ?? simulation.steps[0]
    }
    private var lathe: Bool {
        if case .lathe = simulation.setup { true } else { false }
    }

    @MainActor func png() throws -> Data {
        let render = ImageRenderer(content:self.frame(width:900,height:450))
        render.scale = 2
        guard let image = render.cgImage,
              let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
            throw MCPFailure("Cannot render the removal frame.")
        }
        return data
    }

    var body: some View {
        VStack(spacing:12) {
            HStack(spacing:10) {
                Text(lathe ? "TURNING" : "MILLING").tracking(1.6).foregroundStyle(.mint)
                Divider().frame(height:14)
                Text("\(step.id)  \(step.operation)")
                Text(step.side).foregroundStyle(.secondary)
                if step.stations > 1 { Text("·  \(state.station) of \(step.stations)") }
                Spacer()
                if step.contacts.contains(where:{ $0.station == state.station }) {
                    Label("Fixture contact",systemImage:"exclamationmark.triangle.fill").foregroundStyle(.red)
                } else if !step.warnings.isEmpty {
                    Label("Review",systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }.font(.headline)
            Canvas { ctx,size in
                var draft = StockDiagram(context:ctx,size:size,simulation:simulation,state:state)
                draft.draw()
            }
            .accessibilityLabel("\(step.operation), \(state.removedMM3.formatted()) cubic millimeters removed")
            HStack(spacing:18) {
                stat("CYCLE",state.elapsedSeconds,"s")
                stat("REMOVED",state.removedMM3 / 1000,"cm³")
                stat("STOCK LEFT",state.remainingMM3 / 1000,"cm³")
                stat("TO FINISH",state.excessMM3 / 1000,"cm³")
                Spacer(minLength:2)
                if let tool = state.tool {
                    VStack(alignment:.trailing,spacing:3) {
                        Text(tool.kind.uppercased()).tracking(1).font(.caption.bold()).foregroundStyle(.orange)
                        Text("\(tool.kind == "Insert" ? "W " : "Ø")\(tool.diameterMM.formatted()) mm").font(.headline)
                    }
                }
            }.monospacedDigit()
            GeometryReader { proxy in
                ZStack(alignment:.leading) {
                    Capsule().fill(.white.opacity(0.13))
                    Capsule().fill(.mint).frame(width:proxy.size.width * state.fraction)
                }
            }.frame(height:4)
        }.padding(20).foregroundStyle(.white)
            .background(LinearGradient(colors:[Color(red:0.055,green:0.115,blue:0.18),Color(red:0.023,green:0.047,blue:0.09)],
                                       startPoint:.topLeading,endPoint:.bottomTrailing))
            .environment(\.colorScheme,.dark)
    }
    private func stat(_ label: String, _ value: Double, _ unit: String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).tracking(1).font(.caption.bold()).foregroundStyle(.secondary)
            Text("\(value,specifier:"%.2f") \(unit)").font(.headline)
        }
    }
}
private struct StockDiagram {
    var context: GraphicsContext
    let size: CGSize
    let simulation: StockSimulation
    let state: StockSimulation.State

    private let ink = Color(red:0.03,green:0.07,blue:0.12)
    private let steel = Color(red:0.35,green:0.57,blue:0.72)
    private let bronze = Color(red:0.86,green:0.46,blue:0.12)
    private var active: StockSimulation.Step { simulation.steps.first { $0.id == state.operationID } ?? simulation.steps[0] }
    private var contact: Bool { active.contacts.contains { $0.station == state.station } }

    mutating func draw() {
        var grid = Path()
        for x in stride(from:0.0,to:size.width,by:24) {
            grid.move(to:.init(x:x,y:0))
            grid.addLine(to:.init(x:x,y:size.height))
        }
        for y in stride(from:0.0,to:size.height,by:24) {
            grid.move(to:.init(x:0,y:y))
            grid.addLine(to:.init(x:size.width,y:y))
        }
        context.stroke(grid,with:.color(.white.opacity(0.065)),lineWidth:0.65)
        switch simulation.setup {
        case .lathe(let r): lathe(r)
        case .mill(let r): mill(r)
        }
    }

    private func stripe(_ path: Path, _ tone: Color, vertical: Bool = false) {
        let rect = path.boundingRect
        let end = vertical ? CGPoint(x:rect.maxX,y:rect.minY) : CGPoint(x:rect.minX,y:rect.maxY)
        let colors = [tone.opacity(0.68),tone,.white.opacity(0.84),tone,tone.opacity(0.55)]
        context.fill(path,with:.linearGradient(.init(colors:colors), startPoint:rect.origin,endPoint:end))
        context.stroke(path,with:.color(tone),lineWidth:1)
    }

    private func line(_ path: Path, _ tone: Color, dash: Bool = false) {
        context.stroke(path,with:.color(tone),style:.init(lineWidth:1.2,dash:dash ? [4,3] : []))
    }

    private func caption(_ text: String, x: Double, y: Double) {
        context.draw(Text(text).font(.system(size:11,weight:.medium,design:.monospaced))
            .foregroundColor(.white.opacity(0.86)), at:CGPoint(x:x,y:y))
    }

    private func polygon(_ vertices: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(vertices)
        path.closeSubpath()
        return path
    }

    private func lathe(_ r: TurningSetup.Report) {
        let m = r.machine
        let scale = min((size.width-68)/m.stockLengthMM,(size.height-96)/m.stockDiameterMM)
        let cx = size.width/2, cy = size.height/2 + 6
        let start = cx-simulation.length*scale/2
        let radius = scale*m.stockDiameterMM/2
        let stock = CGRect(x:cx-scale*m.stockLengthMM/2,y:cy-radius,width:scale*m.stockLengthMM,height:2*radius)
        let length = simulation.length*scale
        let prep = state.operationID == 0 ? state.cutFraction : 1
        let billet = stock.insetBy(dx:(stock.width-length)*prep/2,dy:0)
        stripe(Path(billet),steel)
        let grip = simulation.grip*scale
        let jawX = active.side == "Left" ? start+length-grip : start
        var gripRadius = 0.0
        let table = Dictionary(uniqueKeysWithValues:r.operations.map { ($0.id,$0) })
        for step in simulation.steps {
            guard let op = table[step.id] else { continue }
            let current = step.id == state.operationID
            let amount = current ? state.cutFraction : (state.elapsedSeconds >= step.endSeconds ? 1.0 : 0.0)
            let p = StockSimulation.advance(op,blank:m.stockDiameterMM,fraction:amount)
            let right = op.side == "Right"
            let bore = op.operation.hasPrefix("Bore")
            let leftX = start + scale*op.startMM, rightX = start + scale*op.endMM
            let a = scale*op.firstDiameterMM/2, b = scale*op.lastDiameterMM/2
            let x0 = right ? rightX : leftX, x1 = right ? leftX : rightX
            let h0 = right ? b : a, h1 = right ? a : b
            let x = x0 + (x1-x0)*p, h = h0 + (h1-h0)*p
            // After a flip the chuck closes on the actual profile left by
            // earlier passes, including a partly finished taper.
            let lo = max(leftX,jawX), hi = min(rightX,jawX+grip)
            if !bore, lo < hi {
                if lo < min(x0,x) || hi > max(x0,x) {
                    gripRadius = radius
                } else {
                    let widest = a > b ? lo : hi
                    gripRadius = max(gripRadius,a+(b-a)*(widest-leftX)/(rightX-leftX))
                }
            }
            for sign in [-1.0,1.0] {
                let edge = bore ? cy : cy+sign*radius
                func point(_ u:Double,_ v:Double) -> CGPoint { .init(x:u,y:cy+sign*v) }
                let cut = polygon([.init(x:x0,y:edge),point(x0,h0),point(x,h),.init(x:x,y:edge)])
                context.fill(cut,with:.color(ink))
                let excess = polygon([.init(x:x,y:edge),point(x,h),point(x1,h1),.init(x:x1,y:edge)])
                context.fill(excess,with:.color(.orange.opacity(0.36)))
                var section = Path()
                section.addLines([point(x0,h0),point(x1,h1)])
                line(section,current ? .orange : .mint)
            }
        }
        line(Path(stock),.white.opacity(0.4),dash:true)
        var axis = Path()
        axis.addLines([.init(x:0,y:cy),.init(x:size.width,y:cy)])
        line(axis,.white.opacity(0.5),dash:true)
        if active.side != "Review" && active.side != "Prep" && simulation.grip > 0 {
            for y in [cy-gripRadius-18,cy+gripRadius] {
                stripe(Path(CGRect(x:jawX,y:y,width:grip,height:18)),contact ? .red : .gray)
            }
            caption("CHUCK",x:min(size.width-30,max(30,jawX+grip/2)),y:cy+gripRadius+30)
        }
        if let tool = state.tool {
            let x = start + scale*(tool.edgeCenterXMM ?? tool.xMM)
            let y = cy-scale*(tool.edgeCenterYMM ?? tool.yMM)
            let corner = scale*simulation.noseRadiusMM
            let width = max(3,scale*tool.diameterMM)
            if tool.kind == "Insert" {
                let edge = min(y-8,max(8,width))
                stripe(Path(CGRect(x:x-width/2,y:6,width:width,height:max(0,y-edge))),contact ? .red : bronze,vertical:true)
                let insert = CGRect(x:x-width/2,y:y+corner-edge,width:width,height:edge)
                stripe(Path(roundedRect:insert,cornerRadius:corner),.yellow,vertical:true)
            } else {
                let left = active.side == "Left"
                let span = min(tool.projectionMM*scale,left ? x : size.width-x)
                let rect = CGRect(x:left ? x-span : x,y:cy-width/2,width:span,height:width)
                stripe(Path(rect),bronze)
                let shank = CGRect(x:x-width/6,y:y,width:width/3,height:max(0,cy-y))
                stripe(Path(shank),bronze,vertical:true)
            }
            let tip = CGRect(x:x-corner,y:y-corner,width:2*corner,height:2*corner)
            context.fill(Path(ellipseIn:tip),with:.color(.yellow))
            caption(String(format:"X %.2f    Ø %.2f mm", tool.xMM, tool.yMM*2),x:cx,y:size.height-8)
        }
    }

    private func mill(_ r: MillSetup.Report) {
        let m = r.machine
        let panelWidth = size.width * 0.59
        let scale = min((panelWidth-20)/m.stockXMM,(size.height-30)/(m.stockYMM+2*m.jawWidthMM))
        let cx = panelWidth/2, cy = size.height/2
        let stock = CGRect(x:cx-m.stockXMM*scale/2,y:cy-m.stockYMM*scale/2,width:m.stockXMM*scale,height:m.stockYMM*scale)
        // Face and square all three envelope dimensions together. Match the
        // interpolated blank to the material remaining at this instant.
        var prep = 1.0
        if active.side == "Prep" {
            var lo = 0.0, hi = 1.0
            for _ in 0..<34 {
                let mid = (lo+hi)/2
                let w = m.stockXMM+(r.widthMM-m.stockXMM)*mid
                let h = m.stockYMM+(r.heightMM-m.stockYMM)*mid
                let t = m.stockZMM+(r.thicknessMM-m.stockZMM)*mid
                if w*h*t > state.remainingMM3 { lo = mid } else { hi = mid }
            }
            prep = (lo+hi)/2
        }
        let part = stock.insetBy(dx:(m.stockXMM-r.widthMM)*scale*prep/2,dy:(m.stockYMM-r.heightMM)*scale*prep/2)
        stripe(Path(part),steel)
        line(Path(stock),.white.opacity(0.35),dash:true)
        if m.jawHeightMM > 0, m.jawWidthMM > 0 {
            let w = m.jawWidthMM*scale
            for y in [part.minY-w,part.maxY] {
                stripe(Path(CGRect(x:part.minX,y:y,width:part.width,height:w)),contact ? .red : .gray)
            }
        }
        let table = Dictionary(uniqueKeysWithValues:r.operations.map { ($0.id,$0) })
        for step in simulation.steps {
            guard let op = table[step.id] else { continue }
            for (i,position) in op.centers.enumerated() {
                let same = state.operationID == op.id
                let current = same && i+1 == state.station
                let finished = same ? i+1 < state.station : state.elapsedSeconds >= step.endSeconds
                let p = current ? state.cutFraction : (finished ? 1.0 : 0.0)
                let x = cx + (position.x-r.widthMM/2)*scale
                let y = cy - (position.y-r.heightMM/2)*scale
                let radius = scale*op.diameterMM/2
                let circle = Path(ellipseIn:CGRect(x:x-radius,y:y-radius,width:2*radius,height:2*radius))
                if p > 0 {
                    let recess = op.kind == "Counterbore" || op.kind == "Countersink"
                    if recess, let pilot = r.dimensions["group_\(op.group)_diameter"] {
                        let f = op.kind == "Counterbore" ? 1 : simulation.depthFraction(op,in:r,fraction:p)
                        let rim = scale*(pilot+(op.diameterMM-pilot)*f)/2
                        var ring = Path(ellipseIn:CGRect(x:x-rim,y:y-rim,width:2*rim,height:2*rim))
                        let hole = scale*pilot/2
                        ring.addEllipse(in:CGRect(x:x-hole,y:y-hole,width:2*hole,height:2*hole))
                        context.fill(ring,with:.color(.blue.opacity(0.48)),style:.init(eoFill:true))
                    } else {
                        context.fill(circle,with:.color(ink.opacity(0.4 + 0.6*p*op.depthMM/r.thicknessMM)))
                    }
                }
                line(circle,current ? .yellow : (finished ? .mint : .white.opacity(0.5)),dash:op.side == "Bottom")
            }
        }
        if let tool = state.tool, let op = table[state.operationID] {
            let x = cx + (tool.xMM-r.widthMM/2)*scale, y = cy-(tool.yMM-r.heightMM/2)*scale
            let d = scale*tool.diameterMM, holder = scale*tool.holderDiameterMM
            let footprint = Path(ellipseIn:.init(x:x-d/2,y:y-d/2,width:d,height:d))
            context.fill(footprint,with:.color(.orange))
            line(Path(ellipseIn:.init(x:x-holder/2,y:y-holder/2,width:holder,height:holder)),contact ? .red : .orange,dash:true)
            elevation(r,op,tool,left:panelWidth)
        } else {
            caption("STOCK PREPARATION",x:(panelWidth+size.width)/2,y:cy)
        }
    }
    private func elevation(_ r:MillSetup.Report,_ op:MillSetup.Operation,_ tool:StockSimulation.Tool,left:Double) {
        let m = r.machine
        let cx = (left+size.width)/2
        let rightWidth = size.width-left
        let scale = min((size.height-84)/(r.thicknessMM+m.reachMM), (rightWidth-20)/max(op.diameterMM*1.8,max(m.holderMM,m.sinkMM)))
        let base = size.height-46, top = base-scale*r.thicknessMM
        let bottom = top + scale*tool.depthMM
        let stock = CGRect(x:left+8,y:top,width:rightWidth-16,height:base-top)
        stripe(Path(stock),steel)
        let half = op.diameterMM*scale/2
        let pilot = (r.dimensions["group_\(op.group)_diameter"] ?? op.diameterMM)*scale/2
        let sink = op.kind == "Countersink"
        let radius = sink ? pilot+(half-pilot)*tool.depthMM/op.depthMM : half
        let tip = sink ? pilot : half
        if op.kind == "Counterbore" || sink {
            let depth = r.dimensions["group_\(op.group)_depth"] ?? r.thicknessMM
            context.fill(Path(CGRect(x:cx-pilot,y:top,width:2*pilot,height:depth*scale)),with:.color(ink))
        }
        let cut = polygon([.init(x:cx-radius,y:top),.init(x:cx+radius,y:top),.init(x:cx+tip,y:bottom),.init(x:cx-tip,y:bottom)])
        context.fill(cut,with:.color(ink))
        line(Path(CGRect(x:cx-half,y:top,width:2*half,height:op.depthMM*scale)),.mint,dash:true)
        let offset = tool.yMM-op.centers[state.station-1].y
        let x = cx+offset*scale
        let toolWidth = tool.diameterMM*scale
        let holder = tool.holderDiameterMM*scale
        let cutter = r.cutter(for:op)
        let apex = bottom+cutter.tip*scale
        let neck = apex-tool.projectionMM*scale
        let shoulder = max(neck,apex-cutter.cone*scale)
        let flute = max(neck,apex-m.fluteMM*scale)
        if shoulder > neck {
            stripe(Path(CGRect(x:x-toolWidth/2,y:neck,width:toolWidth,height:shoulder-neck)),.gray,vertical:true)
        }
        if sink {
            stripe(polygon([.init(x:x-toolWidth/2,y:shoulder),.init(x:x+toolWidth/2,y:shoulder),
                            .init(x:x,y:apex)]),bronze,vertical:true)
        } else {
            stripe(Path(CGRect(x:x-toolWidth/2,y:flute,width:toolWidth,height:bottom-flute)),bronze,vertical:true)
            for tick in stride(from:flute,to:bottom-5,by:7) {
                var edge = Path()
                edge.addLines([.init(x:x-toolWidth/2,y:tick),.init(x:x+toolWidth/2,y:tick+5)])
                line(edge,.yellow)
            }
        }
        stripe(Path(CGRect(x:x-holder/2,y:neck-24,width:holder,height:24)),contact ? .red : .gray,vertical:true)
        caption(op.side.uppercased() + String(format:"    Z −%.2f mm",tool.depthMM),x:cx,y:size.height-14)
    }
}

extension EnvironmentValues {
    @Entry var machiningSource = ""
}

struct SimulateStockButton: View {
    let setup: StockSimulation.Setup
    @State private var presented = false
    var body: some View {
        Button("Simulate…",systemImage:"play.rectangle") { presented = true }
            .help("Sequence cuts, compare stock with the finished profile and inspect workholding")
            .sheet(isPresented:$presented) { StockSimulationPanel(setup:setup) }
    }
}

private struct StockSimulationPanel: View {
    let setup: StockSimulation.Setup
    @Environment(\.dismiss) private var dismiss
    @State private var order: [Int]
    @State private var grip: Double?
    @State private var nose: Double?
    @State private var showingPacket = false
    @Environment(\.machiningSource) private var source
    @State private var fraction = 0.0
    @State private var playing = false
    @State private var speed = 1.0
    @State private var issue: String?

    init(setup:StockSimulation.Setup) {
        self.setup = setup
        _order = State(initialValue:setup.originalIDs)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("Stock removal",systemImage:"cube.transparent").font(.title2.bold())
                Spacer()
                Button("Auto sequence",systemImage:"arrow.up.arrow.down") {
                    playing = false
                    fraction = 0
                    order = setup.suggestedSequence
                }.help("Group cuts by entry side and tool. Open pilots and accessible bores first.")
                Button("Reset sequence") {
                    order = setup.originalIDs
                    fraction = 0
                    grip = nil
                    nose = nil
                    playing = false
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            switch Result(catching:{ try StockSimulation(setup,sequence:order,grip:grip,noseRadiusMM:nose) }) {
            case .failure(let error):
                Text(error.localizedDescription).foregroundStyle(.orange)
            case .success(let simulation):
                preview(simulation)
                    .sheet(isPresented:$showingPacket) {
                        SetupPacketPreview(packet:SetupPacket(simulation,plan:ManufacturingPlan(simulation),source:source))
                    }
            }
            Text("Nominal cuts assume every pass succeeds, even at contact. Check trajectories, approach, feeds and workholding separately.")
                .foregroundStyle(.secondary).font(.caption)
        }
        .padding(18).frame(width:1000,height:640)
        .alert("Review simulation",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    private func preview(_ sim: StockSimulation) -> some View {
        HStack(alignment:.top,spacing:12) {
            if let state = try? sim.state(at:fraction) {
                VStack(alignment:.leading,spacing:8) {
                    let frame = StockSimulationFrame(simulation:sim,state:state)
                    frame.frame(height:337).clipShape(RoundedRectangle(cornerRadius:10))
                    HStack {
                        Button(playing ? "Pause" : "Play",systemImage:playing ? "pause.fill" : "play.fill") {
                            if fraction >= 1 { fraction = 0 }
                            playing.toggle()
                        }
                        Slider(value:$fraction,in:0...1,onEditingChanged:{ if $0 { playing = false } })
                            .accessibilityLabel("Cycle time")
                        Picker("Playback speed",selection:$speed) {
                            ForEach([0.25,1,4],id:\.self) { v in Text("\(v.formatted())×").tag(v) }
                        }.labelsHidden().frame(width:74)
                        Button("Save frame…") { save(frame) }
                    }
                    .task(id:playing) {
                        guard playing else { return }
                        while playing && !Task.isCancelled {
                            do { try await Task.sleep(for:.milliseconds(33)) } catch { return }
                            fraction = min(1,fraction + speed*0.033/30)
                            if fraction >= 1 { playing = false }
                        }
                    }
                    HStack {
                        Text("\(sim.estimate.setupCount) setups · \(sim.estimate.cycleMinutes,specifier:"%.2f") min · \(state.costPerPart,specifier:"%.2f") per part")
                            .monospacedDigit()
                        Spacer()
                        if case .lathe = setup {
                            TextField("Nose radius",value:Binding(get:{ sim.noseRadiusMM },set:{ nose = $0; playing = false }),format:.number)
                                .frame(width:54).textFieldStyle(.roundedBorder)
                            Text("Nose R")
                            TextField("Grip mm",value:Binding(get:{ sim.grip },set:{ grip = $0; playing = false }),format:.number)
                                .frame(width:70).textFieldStyle(.roundedBorder)
                            Text("Grip mm")
                        }
                    }
                    if let active = sim.steps.first(where:{ $0.id == state.operationID }) {
                        ScrollView {
                            VStack(alignment:.leading,spacing:5) {
                                ForEach(Array(active.contacts.enumerated()),id:\.offset) { _, c in
                                    Text("Station \(c.station) · \(c.object) / \(c.obstacle) · margin \(c.clearanceMM,specifier:"%.3f") mm")
                                        .foregroundStyle(.red)
                                }
                                ForEach(Array((active.warnings+sim.warnings).enumerated()),id:\.offset) { _, w in
                                    Text(w).foregroundStyle(.orange)
                                }
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                }.frame(maxWidth:.infinity)
                VStack(alignment:.leading,spacing:6) {
                    Button("Setup & inspection…",systemImage:"doc.text.magnifyingglass") {
                        playing = false
                        showingPacket = true
                    }
                    Text("\(100*(sim.stock-sim.removal)/sim.stock,specifier:"%.1f")% stock utilization").font(.caption).foregroundStyle(.secondary)
                    Text("Operation sequence").font(.headline)
                    Text("Select a cut to inspect it halfway through.").font(.caption).foregroundStyle(.secondary)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing:5) {
                                ForEach(sim.steps) { step in
                                    row(step,in:sim,selected:step.id == state.operationID).id(step.id)
                                }
                            }
                        }.onChange(of:state.operationID) { _, id in
                            if playing { proxy.scrollTo(id,anchor:.center) }
                        }
                    }
                }.frame(width:264)
            }
        }
    }

    private func row(_ step:StockSimulation.Step,in sim:StockSimulation,selected:Bool) -> some View {
        HStack {
            Button {
                playing = false
                let cut = step.endSeconds-step.startSeconds-Double(step.stations)*sim.estimate.rates.secondsPerStation
                let time = step.startSeconds + sim.estimate.rates.secondsPerStation + max(0,cut)/Double(step.stations)/2
                fraction = sim.cycleSeconds > 0 ? min(1,time/sim.cycleSeconds) : 0
            } label: {
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:4) {
                        if !step.contacts.isEmpty || !step.warnings.isEmpty {
                            Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(step.contacts.isEmpty ? Color.orange : .red)
                        }
                        Text("\(step.id) · \(step.operation)").font(.headline)
                    }
                    Text("\(step.side) · \(step.endSeconds-step.startSeconds,specifier:"%.1f") s").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let index = order.firstIndex(of:step.id) {
                Button { move(index,to:index-1) } label: { Image(systemName:"chevron.up") }
                    .disabled(index == 0).accessibilityLabel("Move earlier")
                Button { move(index,to:index+1) } label: { Image(systemName:"chevron.down") }
                    .disabled(index == order.count-1).accessibilityLabel("Move later")
            }
        }.padding(7).background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:7))
    }

    private func move(_ index:Int,to:Int) {
        var proposed = order
        proposed.swapAt(index,to)
        playing = false
        do {
            let revised = try StockSimulation(setup,sequence:proposed,grip:grip,noseRadiusMM:nose)
            order = proposed
            if let step = revised.steps.first(where:{ $0.id == proposed[to] }), revised.cycleSeconds > 0 {
                fraction = (step.startSeconds+step.endSeconds)/(2*revised.cycleSeconds)
            }
        } catch { issue = error.localizedDescription }
    }

    private func save(_ frame: StockSimulationFrame) {
        playing = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Stock removal.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try frame.png().write(to:url,options:.atomic) }
        catch { issue = error.localizedDescription }
    }
}
