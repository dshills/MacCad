import SwiftUI
import MacCadCore

/// Select the smallest orderable blank from a regular series. Use the same
/// machining allowances as the illustrative setups, even on custom machines.
enum BlankSelection {
    static func round(_ minimum: Double, pitch: Double) throws -> Double {
        guard (0.001...1e6).contains(pitch) else { throw MCPFailure("Choose a stock increment from 0.001 to 1,000,000 mm.") }
        return ceil(minimum/pitch)*pitch
    }

    static func lathe(_ tooling: TurningSetup.Tooling, for profile: TurningProfile, pitch: Double) throws -> TurningSetup.Tooling {
        var t = tooling
        t.stockDiameterMM = try round((profile.points.map(\.y).max() ?? 0)*2 + 2, pitch:pitch)
        t.stockLengthMM = try round((profile.points.map(\.x).max() ?? 0) + 4, pitch:pitch)
        return t
    }

    static func mill(_ machine: MillSetup.Machine, for plate: PlateRecipe, pitch: Double) throws -> MillSetup.Machine {
        var m = machine
        m.stockXMM = try round(plate.size.x+2, pitch:pitch)
        m.stockYMM = try round(plate.size.y+2, pitch:pitch)
        m.stockZMM = try round(plate.size.z+1, pitch:pitch)
        return m
    }
}

struct SelectBlank: View {
    let choose: (Double) -> Void
    var body: some View {
        Menu("Size stock to fit…") {
            ForEach([1, 2, 5, 10, 25], id:\.self) { pitch in
                Button("Round up to \(pitch) mm") { choose(Double(pitch)) }
            }
            Divider()
            Text("Includes machining allowance")
        }.help("Select a blank by rounding each dimension up after adding machining allowance")
    }
}

extension StockSimulation.Setup {
    var suggestedSequence: [Int] {
        switch self {
        case .lathe(let r):
            // Approach a nested bore from the open end. Leave grooves until
            // the external lands have been brought down to size.
            func key(_ op: TurningSetup.Operation) -> (Int,Int,Double,Int) {
                let side = op.side == "Left" ? 0 : op.side == "Right" ? 1 : 2
                let stage = op.operation.hasPrefix("Turn") ? 0 : op.operation == "Groove" ? 1 : 2
                return (side,stage,side == 1 ? -op.endMM : op.startMM,op.id)
            }
            return r.operations.sorted { key($0) < key($1) }.map(\.id)
        case .mill(let r):
            func key(_ op: MillSetup.Operation) -> (Int,Int,Int) {
                let side = op.group == 0 ? 0 : op.side == "Top" ? 1 : 2
                let stage = op.kind == "Countersink" ? 2 : op.kind == "Counterbore" ? 1 : 0
                return (side,stage,op.id)
            }
            return r.operations.sorted { key($0) < key($1) }.map(\.id)
        }
    }
}

/// Tool station coordinates are referenced to the nominal cutting point.
/// A countersink has an additional nose extending into the pilot. Keep the
/// screening, the section drawing and the MCP report on the same geometry.
struct MillCutter {
    let machine: MillSetup.Machine
    let sink: Bool
    let orbit, tool, tip, cone: Double

    init(machine m: MillSetup.Machine, sink: Bool, diameter: Double, pilot: Double) {
        machine = m
        self.sink = sink
        tool = sink ? m.sinkMM : m.cutterMM
        orbit = sink ? 0 : max(0,(diameter-tool)/2)
        tip = sink ? min(tool,pilot)/(2*tan(m.angleDegrees * .pi/360)) : 0
        cone = sink ? tool/(2*tan(m.angleDegrees * .pi/360)) : 0
    }

    func margins(offset: Double, thickness: Double, depth: Double) -> (cutter: Double, holder: Double) {
        let m = machine
        let entry = thickness-depth-tip-m.jawHeightMM
        let holder = max(offset-orbit-m.holderMM/2,entry+m.reachMM)
        // At an offset within a cone, the first point that can touch the
        // jaw is above the apex. A full-diameter cylinder overstates contact.
        let start = cone * min(1,max(0,(offset-orbit)*2/tool))
        let cutter = max(offset-orbit-tool/2,entry+start,start-m.reachMM)
        return (cutter,holder)
    }
}

extension MillSetup.Report {
    func cutter(for op: MillSetup.Operation) -> MillCutter {
        MillCutter(machine:machine,sink:op.kind == "Countersink",diameter:op.diameterMM,
                   pilot:dimensions["group_\(op.group)_diameter"] ?? 0)
    }
}

struct ManufacturingPlan: Encodable {
    struct Feature: Encodable {
        let id: Int
        let kind, side, tool: String
        var group: Int?
        var stations: [MillSetup.Station]?
        var startMM, endMM, firstDiameterMM, lastDiameterMM, depthMM: Double?
        let requiredReachMM, reachMarginMM: Double
        var fluteMarginMM: Double?
        let warnings: [String]
        let contacts: [StockSimulation.Contact]
        var disposition: String {
            if !contacts.isEmpty { return "Contact" }
            if reachMarginMM < 0 || (fluteMarginMM ?? 0) < 0 || side == "Review" { return "Limited" }
            return warnings.isEmpty ? "Clear" : "Review"
        }
        var dimension: String {
            if let startMM, let endMM, let firstDiameterMM, let lastDiameterMM {
                let bore = firstDiameterMM == lastDiameterMM ? "Ø\(mm(firstDiameterMM))" : "Ø\(mm(firstDiameterMM)) → \(mm(lastDiameterMM))"
                return "X \(mm(startMM))–\(mm(endMM))    \(bore)"
            }
            if let group, let stations, let firstDiameterMM, let depthMM {
                return "G\(group)   \(stations.count) × Ø\(mm(firstDiameterMM))   ↧\(mm(depthMM))"
            }
            return "Prepare blank"
        }
    }
    struct Check: Encodable {
        let dimension: String
        let nominalMM: Double
        let instrument, datum: String
        let results: [TurningSetup.Inspection]

        init(key: String, value: Double, readings: [TurningSetup.Inspection]) {
            dimension = key
            nominalMM = value
            results = readings.filter { $0.reading.dimension == key }
            if key.hasPrefix("station_") {
                instrument = "Height gauge"; datum = "Left face"
            } else if key.hasPrefix("land_") {
                instrument = "OD micrometer"; datum = "Spindle axis"
            } else if key.hasPrefix("corner_") {
                instrument = "Comparator"; datum = "Profile vertex"
            } else if key.contains("_x_") || key.contains("_y_") {
                instrument = "CMM"; datum = key.contains("_x_") ? "Left edge" : "Lower edge"
            } else if key.hasSuffix("_depth") {
                instrument = "Depth gauge"; datum = "Entry face"
            } else if key.hasSuffix("_recess") {
                instrument = "Comparator"; datum = "Entry face"
            } else if key.contains("diameter") {
                instrument = "Bore gauge"; datum = "Bore axis"
            } else {
                instrument = "Micrometer"; datum = "Opposite face"
            }
        }
    }
    let stock: String
    let utilizationPercent: Double
    let suggestedSequence: [Int]
    let features: [Feature]
    let inspection: [Check]
    let tooling: String
    let datum: String

    init(_ simulation: StockSimulation) {
        suggestedSequence = simulation.setup.suggestedSequence
        utilizationPercent = 100 * (simulation.stock-simulation.removal)/simulation.stock
        let dimensions: [String:Double]
        let readings: [TurningSetup.Inspection]
        switch simulation.setup {
        case .lathe(let r):
            let m = r.machine
            stock = "Ø\(mm(m.stockDiameterMM)) × \(mm(m.stockLengthMM))"
            datum = "X from left face   /   diameters about spindle axis"
            tooling = "Insert W\(mm(m.toolWidthMM)) R\(mm(simulation.noseRadiusMM))   ·   Bar Ø\(mm(m.barDiameterMM))   ·   Reach \(mm(m.reachMM))   ·   Grip \(mm(simulation.grip))"
            dimensions = r.dimensions
            readings = r.inspection
            let lookup = Dictionary(uniqueKeysWithValues:r.operations.map { ($0.id,$0) })
            features = simulation.steps.compactMap { step -> Feature? in
                guard let op = lookup[step.id] else { return nil }
                let right = simulation.length-op.startMM
                let reach = op.side == "Left" ? op.endMM : op.side == "Right" ? right : min(right,op.endMM)
                return Feature(id:step.id,kind:step.operation,side:step.side,
                               tool:op.operation.hasPrefix("Bore") ? "Boring bar" : "Insert",
                               startMM:op.startMM,endMM:op.endMM,firstDiameterMM:op.firstDiameterMM,lastDiameterMM:op.lastDiameterMM,
                               requiredReachMM:reach,reachMarginMM:m.reachMM-reach,warnings:step.warnings,contacts:step.contacts)
            }
        case .mill(let r):
            let m = r.machine
            stock = "\(mm(m.stockXMM)) × \(mm(m.stockYMM)) × \(mm(m.stockZMM))"
            datum = "XY from lower left in top view   /   depth from entry face"
            tooling = "End mill Ø\(mm(m.cutterMM))   ·   Sink Ø\(mm(m.sinkMM)) / \(mm(m.angleDegrees))°   ·   Flute \(mm(m.fluteMM))   ·   Reach \(mm(m.reachMM))   ·   Holder Ø\(mm(m.holderMM))"
            dimensions = r.dimensions
            readings = r.inspection
            let lookup = Dictionary(uniqueKeysWithValues:r.operations.map { ($0.id,$0) })
            features = simulation.steps.compactMap { step -> Feature? in
                guard let op = lookup[step.id], op.group > 0 else { return nil }
                let cutter = r.cutter(for:op)
                let reach = op.depthMM+cutter.tip
                return Feature(id:step.id,kind:step.operation,side:step.side,tool:cutter.sink ? "Countersink" : "End mill",
                               group:op.group,stations:op.centers,firstDiameterMM:op.diameterMM,depthMM:op.depthMM,
                               requiredReachMM:reach,reachMarginMM:m.reachMM-reach,fluteMarginMM:m.fluteMM-reach,
                               warnings:step.warnings,contacts:step.contacts)
            }
        }
        inspection = dimensions.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { Check(key:$0,value:dimensions[$0]!,readings:readings) }
    }
}

private func mm(_ value: Double) -> String {
    value.formatted(.number.grouping(.never).precision(.fractionLength(0...4)))
}

/// One set of fixed-size, print-ready pages for the Mac preview and MCP.
/// Long patterns continue onto inspection pages with the original keys.
struct SetupPacket {
    let source: String
    let simulation: StockSimulation
    let plan: ManufacturingPlan
    let pages: [Sheet]

    struct Sheet {
        let title, subtitle: String
        let headings: [String]
        let widths: [CGFloat]
        let rows: [[String]]
    }

    init(_ sim: StockSimulation, plan: ManufacturingPlan, source: String = "") {
        self.source = source
        self.simulation = sim
        self.plan = plan
        var pages = [Sheet(title:"Setup drawing",subtitle:plan.datum,headings:[],widths:[],rows:[])]
        func table(_ title: String, _ subtitle: String, _ headings: [String], _ widths: [CGFloat], _ rows: [[String]]) {
            for start in stride(from:0,to:rows.count,by:17) {
                pages.append(Sheet(title:title,subtitle:subtitle,headings:headings,widths:widths,
                                   rows:Array(rows.dropFirst(start).prefix(17))))
            }
        }
        let byID = Dictionary(uniqueKeysWithValues:plan.features.map { ($0.id,$0) })
        let operations: [[String]] = sim.steps.map { step in
            let feature = byID[step.id]
            let margin = feature.map { mm($0.reachMarginMM) } ?? "—"
            let status = feature?.disposition ?? (step.warnings.isEmpty ? "Prep" : "Review")
            return ["\(step.id)",step.side,step.operation,feature?.dimension ?? "Prepare blank",
                    feature?.tool ?? "—",margin,status]
        }
        table("Operation sequence",plan.tooling,
              ["ID","Approach","Feature","Nominal geometry","Cutter","Reach left","Screen"],
              [36,76,119,260,114,90,75],operations)
        var notes = sim.warnings.map { ["Setup",$0] }
        for step in sim.steps {
            notes += step.warnings.map { ["ID \(step.id)",$0] }
            for contact in step.contacts {
                notes.append(["ID \(step.id)","Station \(contact.station)  ·  \(contact.object) / \(contact.obstacle)  ·  clearance \(mm(contact.clearanceMM)) mm"])
            }
        }
        table("Setup review","Check each flagged condition before machining.",["Source","Condition"],[86,684],notes)
        let checks: [[String]] = plan.inspection.flatMap { check -> [[String]] in
            let columns = [check.dimension,mm(check.nominalMM),check.instrument,check.datum]
            if check.results.isEmpty { return [columns+["________","________",""]] }
            return check.results.map { result in
                let reading = result.reading
                return columns + ["\(mm(reading.lowerMM)) / \(mm(reading.upperMM))",mm(reading.actualMM),result.passed ? "Pass" : "Fail"]
            }
        }
        table("Inspection plan","Signed deviations from nominal. Supply limits from the approved drawing. Blank entries await measurement.",
              ["Dimension","Nominal","Instrument","Datum","Limits","Actual","Result"],
              [164,75,123,120,145,82,61],checks)
        self.pages = pages
    }

    @MainActor func pdf() throws -> Data {
        let bytes = NSMutableData()
        var box = CGRect(x:0,y:0,width:842,height:595)
        guard let consumer = CGDataConsumer(data:bytes),
              let context = CGContext(consumer:consumer,mediaBox:&box,nil) else { throw MCPFailure("Cannot create setup sheets.") }
        for index in pages.indices {
            let renderer = ImageRenderer(content:SetupPage(packet:self,index:index))
            context.beginPDFPage(nil)
            renderer.render { _, draw in draw(context) }
            context.endPDFPage()
        }
        context.closePDF()
        return bytes as Data
    }
}

private struct SetupPage: View {
    let packet: SetupPacket
    let index: Int
    private let sea = Color(red:0.02,green:0.4,blue:0.42)
    private let ink = Color(red:0.04,green:0.12,blue:0.21)
    private var sheet: SetupPacket.Sheet { packet.pages[index] }
    private var plan: ManufacturingPlan { packet.plan }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                Text("MACCAD    /    MANUFACTURING").tracking(1.7).foregroundStyle(sea)
                Spacer()
                Text(verbatim:packet.source).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("MILLIMETERS     •     \(index+1) / \(packet.pages.count)")
            }.font(.system(size:10,weight:.semibold))
            Text(sheet.title).font(.system(size:24,weight:.bold)).padding(.top,10)
            Text(sheet.subtitle).font(.system(size:11,weight:.medium)).padding(.vertical,7)
            if index == 0 {
                drawing
            } else {
                tableRow(sheet.headings,heading:true)
                ForEach(sheet.rows.indices,id:\.self) { i in
                    tableRow(sheet.rows[i],heading:false)
                        .background(i.isMultiple(of:2) ? sea.opacity(0.065) : .clear)
                }
            }
            Spacer()
            Rectangle().fill(sea).frame(height:1)
            HStack {
                Text("Nominal geometry   /   Verify tolerances, workholding, trajectories and machine limits independently.")
                Spacer()
                Text("NTS").bold()
            }.font(.system(size:10)).padding(.top,8)
        }
        .foregroundStyle(ink).monospacedDigit().padding(.horizontal,36).padding(.vertical,28)
        .frame(width:842,height:595,alignment:.topLeading).background(.white).environment(\.colorScheme,.light)
    }

    private func tableRow(_ cells: [String], heading: Bool) -> some View {
        HStack(spacing:0) {
            ForEach(cells.indices,id:\.self) { i in
                Text(verbatim:cells[i]).font(.system(size:10.5,weight:heading ? .semibold : .regular))
                    .minimumScaleFactor(0.62).lineLimit(1)
                    .foregroundStyle(heading ? .white : ["Fail","Limited","Contact"].contains(cells[i]) ? .red : ink)
                    .padding(.horizontal,6).frame(width:sheet.widths[i],alignment:.leading)
            }
        }.frame(height:23).background(heading ? ink : .clear)
    }

    private var drawing: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                metric("BLANK",plan.stock)
                metric("UTILIZATION",String(format:"%.1f%%",plan.utilizationPercent))
                metric("SETUPS","\(packet.simulation.estimate.setupCount)")
                metric("CHECKS","\(plan.inspection.count)")
                metric("CYCLE",String(format:"%.2f min",packet.simulation.estimate.cycleMinutes))
            }.padding(14).background(sea.opacity(0.08))
            Canvas { ctx,size in
                let center = CGPoint(x:size.width/2,y:size.height/2)
                func line(_ a: CGPoint, _ b: CGPoint, dashed: Bool = false) {
                    var path = Path()
                    path.addLines([a,b])
                    ctx.stroke(path,with:.color(sea),style:.init(lineWidth:0.85,dash:dashed ? [5,2] : []))
                }
                func outline(_ path:Path, fill:Color, dashed:Bool = false) {
                    ctx.fill(path,with:.color(fill))
                    ctx.stroke(path,with:.color(ink),style:.init(lineWidth:1.1,dash:dashed ? [3,2] : []))
                }
                func dimensions(_ box: CGRect, width: String, height: String) {
                    let x = box.maxX+18, y = box.maxY+20
                    for u in [box.minX,box.maxX] {
                        line(.init(x:u,y:box.maxY+3),.init(x:u,y:y+4))
                    }
                    for v in [box.minY,box.maxY] {
                        line(.init(x:box.maxX+3,y:v),.init(x:x+4,y:v))
                    }
                    line(.init(x:box.minX,y:y),.init(x:box.maxX,y:y))
                    line(.init(x:x,y:box.minY),.init(x:x,y:box.maxY))
                    ctx.draw(Text(width).font(.system(size:12,weight:.semibold)),at:.init(x:center.x,y:y+12))
                    ctx.draw(Text(height).font(.system(size:12,weight:.semibold)),at:.init(x:x+6,y:center.y),anchor:.leading)
                }
                let fill = sea.opacity(0.14)
                switch packet.simulation.setup {
                case .mill(let r):
                    let scale = min((size.width-200)/r.widthMM,(size.height-84)/r.heightMM)
                    let w = r.widthMM*scale, h = r.heightMM*scale
                    let box = CGRect(x:center.x-w/2,y:center.y-h/2,width:w,height:h)
                    outline(Path(box),fill:fill)
                    for op in r.operations.reversed() {
                        let d = op.diameterMM*scale
                        for p in op.centers {
                            let x = box.minX+p.x*scale, y = box.maxY-p.y*scale
                            outline(Path(ellipseIn:.init(x:x-d/2,y:y-d/2,width:d,height:d)),
                                    fill:op.kind == "Through bore" ? .white : sea.opacity(0.2),dashed:op.side == "Bottom")
                            line(.init(x:x-3,y:y),.init(x:x+3,y:y))
                            line(.init(x:x,y:y-3),.init(x:x,y:y+3))
                        }
                    }
                    dimensions(box,width:mm(r.widthMM)+"   ·   T "+mm(r.thicknessMM),height:mm(r.heightMM))
                case .lathe(let r):
                    let outer = r.operations.filter { !$0.operation.hasPrefix("Bore") }
                    let d = outer.map { max($0.firstDiameterMM,$0.lastDiameterMM) }.max() ?? r.machine.stockDiameterMM
                    let length = packet.simulation.length
                    let scale = min((size.width-200)/length,(size.height-84)/d)
                    let x0 = center.x-length*scale/2
                    for bore in [false,true] {
                        var points = [CGPoint]()
                        let ops = r.operations.filter { $0.operation.hasPrefix("Bore") == bore }.sorted { $0.startMM < $1.startMM }
                        for op in ops {
                            points.append(.init(x:x0+op.startMM*scale,y:center.y-op.firstDiameterMM*scale/2))
                            points.append(.init(x:x0+op.endMM*scale,y:center.y-op.lastDiameterMM*scale/2))
                        }
                        guard !points.isEmpty else { continue }
                        var path = Path()
                        path.addLines(points + points.reversed().map { .init(x:$0.x,y:2*center.y-$0.y) })
                        path.closeSubpath()
                        outline(path,fill:bore ? .white : fill)
                    }
                    line(.init(x:x0-15,y:center.y),.init(x:center.x+length*scale/2+15,y:center.y),dashed:true)
                    dimensions(.init(x:x0,y:center.y-d*scale/2,width:length*scale,height:d*scale),width:mm(length),height:"Ø"+mm(d))
                }
            }.frame(height:289)
            Text(plan.tooling).font(.system(size:12,weight:.semibold))
            Text("\(plan.features.count) features   ·   \(packet.simulation.steps.count) operations   ·   \(packet.simulation.steps.flatMap(\.contacts).count) fixture contacts")
                .font(.system(size:11)).foregroundStyle(sea)
        }
    }

    private func metric(_ name:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(name).tracking(1).font(.system(size:9,weight:.bold)).foregroundStyle(sea)
            Text(value).font(.system(size:15,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct SetupPacketPreview: View {
    let packet: SetupPacket
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var issue: String?

    var body: some View {
        VStack {
            HStack {
                Picker("Sheet",selection:$index) {
                    ForEach(packet.pages.indices,id:\.self) { i in Text("\(i+1) · \(packet.pages[i].title)").tag(i) }
                }.frame(width:245)
                Spacer()
                Button("Save PDF…",systemImage:"square.and.arrow.down") {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.pdf]
                    panel.nameFieldStringValue = "Setup and inspection.pdf"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { try packet.pdf().write(to:url,options:.atomic) }
                    catch { issue = error.localizedDescription }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            SetupPage(packet:packet,index:index).shadow(radius:3)
        }.padding(16)
        .alert("Cannot save setup",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
}
