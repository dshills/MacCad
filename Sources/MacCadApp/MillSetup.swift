import SwiftUI
import MacCadCore
import MacCadSketch
import MacCadPersistence

/// Rectangular stock and circular features verified by PlateRecipe. The shop
/// uses finished-part coordinates even when the part is turned over.
enum MillSetup {
    struct Machine: Codable {
        var travelXMM, travelYMM, travelZMM: Double
        var stockXMM, stockYMM, stockZMM: Double
        var cutterMM, fluteMM, reachMM, holderMM: Double
        var sinkMM, angleDegrees, jawHeightMM, jawWidthMM: Double
        var valid: Bool {
            [travelXMM, travelYMM, travelZMM, stockXMM, stockYMM, stockZMM, cutterMM,
             fluteMM, reachMM, holderMM, sinkMM].allSatisfy { (0.001...1e6).contains($0) }
                && (1...179).contains(angleDegrees) && (0...1e6).contains(jawHeightMM)
                && (0...1e6).contains(jawWidthMM) && reachMM >= fluteMM && holderMM >= cutterMM
        }
    }
    struct Station: Codable {
        let x, y: Double
    }
    struct Operation: Codable, Identifiable {
        let id, group: Int
        let side, kind: String
        let diameterMM, depthMM, removedMM3: Double
        let centers: [Station]
        let warnings: [String]
    }
    struct Report: Codable {
        var estimate: ShopEstimate?
        let machine: Machine
        let widthMM, heightMM, thicknessMM, stockVolumeMM3, removalMM3: Double
        let setups: [String]
        let warnings: [String]
        let operations: [Operation]
        let dimensions: [String: Double]
        let inspection: [TurningSetup.Inspection]
        let scope: String
    }

    static func sample(_ plate: PlateRecipe) -> Machine {
        let size = plate.size
        return Machine(travelXMM:400, travelYMM:260, travelZMM:180, stockXMM:ceil(size.x+2),
                       stockYMM:ceil(size.y+2), stockZMM:ceil(size.z+1),
                       cutterMM:4, fluteMM:18, reachMM:32, holderMM:27, sinkMM:16, angleDegrees:90,
                       jawHeightMM:8, jawWidthMM:8)
    }

    static func plan(_ plate: PlateRecipe, volume: Double, machine m: Machine,
                     readings: [TurningSetup.Reading] = []) throws -> Report {
        let w = plate.size.x, h = plate.size.y, thick = plate.size.z
        guard m.valid, volume > 0, m.stockXMM >= w, m.stockYMM >= h, m.stockZMM >= thick else {
            throw MCPFailure("Enclose the plate in positive stock. Check the cutter, flute ≤ reach, holder ≥ cutter and included angle.")
        }
        let stock = m.stockXMM * m.stockYMM * m.stockZMM
        let groups = plate.holeGroups
        var warnings = [String](), ops = [Operation]()
        var dimensions = ["width":w, "height":h, "thickness":thick]
        if m.stockXMM + m.cutterMM > m.travelXMM || m.stockYMM + m.cutterMM > m.travelYMM {
            let rotated = m.stockXMM + m.cutterMM <= m.travelYMM && m.stockYMM + m.cutterMM <= m.travelXMM
            warnings.append(rotated ? "Rotate the stock 90° to fit XY travel." : "Stock plus cutter exceeds XY travel.")
        }
        if m.stockZMM + m.reachMM > m.travelZMM { warnings.append("Stock plus tool projection exceeds Z travel.") }
        if m.jawHeightMM >= thick { warnings.append("Jaws reach the finished face. Check facing and holder clearance.") }
        let square = stock - w*h*thick
        if square > 1e-7 {
            var concerns = [String]()
            if m.stockXMM > w || m.stockYMM > h {
                concerns.append("Reclamp to finish the gripped edges or start from stock cut to size.")
                if m.fluteMM < thick { concerns.append("Edge depth exceeds flute length.") }
            }
            if m.stockZMM - thick > m.fluteMM { concerns.append("Facing allowance exceeds flute length.") }
            ops.append(.init(id:1,group:0,side:"Prep",kind:"Square and face",diameterMM:m.cutterMM,
                             depthMM:m.stockZMM-thick,removedMM3:square,centers:[],warnings:concerns))
        }
        let specific = groups.map(\.drill).filter { $0.blind != nil || $0.recess != nil }
        // A plain through hole can share the only required approach.
        let preferTop = specific.isEmpty || specific.contains(where: \.top)
        for top in [true,false] {
            for (i,group) in groups.enumerated() {
                let d = group.drill
                guard (d.blind == nil && d.recess == nil ? preferTop : d.top) == top else { continue }
                let key = "group_\(i+1)_"
                let centers = group.cuts.map { Station(x:$0.center.x,y:$0.center.y) }
                let depth = d.blind ?? thick
                dimensions[key + "diameter"] = d.diameter
                if let blind = d.blind { dimensions[key + "depth"] = blind }
                for (j,p) in centers.enumerated() {
                    dimensions[key + "x_\(j+1)"] = p.x
                    dimensions[key + "y_\(j+1)"] = p.y
                }
                func cut(_ kind: String, _ dia: Double, _ z: Double, _ removed: Double, sink: Bool = false) {
                    var issues = [String]()
                    let tool = sink ? m.sinkMM : m.cutterMM
                    let cutter = MillCutter(machine:m,sink:sink,diameter:dia,pilot:d.diameter)
                    let reach = z+cutter.tip
                    if sink {
                        if tool < dia { issues.append("Countersink too small.") }
                        if let depth = d.blind, reach > depth + 1e-7 { issues.append("Countersink point reaches the blind floor.") }
                        if cutter.cone > m.reachMM { issues.append("Countersink cone exceeds projection.") }
                        if abs(m.angleDegrees - (d.angle ?? 0)) > 0.01 { issues.append("Countersink angle mismatch.") }
                    } else if tool > dia + 1e-7 { issues.append("Cutter wider than feature.") }
                    if reach > m.fluteMM { issues.append("Cut exceeds flute length.") }
                    if reach > m.reachMM { issues.append("Holder reaches the stock.") }
                    if z > 4*tool { issues.append("Deep cut over 4× tool diameter. Review deflection and chip removal.") }
                    if kind == "Through bore" { issues.append("Allow breakthrough over a sacrificial support.") }
                    if m.jawWidthMM > 0 && m.jawHeightMM > 0 {
                        if let offset = centers.map({ min($0.y,h-$0.y) }).min() {
                            let clearance = cutter.margins(offset:offset,thickness:thick,depth:z)
                            if clearance.cutter <= 0 { issues.append("Cutter intersects a Y jaw envelope.") }
                            if clearance.holder <= 0 { issues.append("Holder intersects a Y jaw envelope.") }
                        }
                    }
                    ops.append(.init(id:ops.count+1,group:i+1,side:top ? "Top" : "Bottom",kind:kind,
                                     diameterMM:dia, depthMM:z, removedMM3:removed * Double(centers.count),
                                     centers:centers, warnings:issues))
                }
                let area = Double.pi * d.diameter * d.diameter / 4
                cut(d.blind == nil ? "Through bore" : "Blind pocket", d.diameter, depth, area*depth)
                if let dia = d.recess {
                    dimensions[key + "recess"] = dia
                    if let z = d.depth {
                        dimensions[key + "recess_depth"] = z
                        cut("Counterbore",dia,z,(Double.pi * dia * dia / 4 - area)*z)
                    } else if let angle = d.angle {
                        let z = (dia - d.diameter) / (2 * tan(angle * .pi/360))
                        let cone = Double.pi * z * (dia*dia + dia*d.diameter + d.diameter*d.diameter) / 12
                        cut("Countersink",dia,z,cone-area*z,sink:true)
                    }
                }
            }
        }
        let removed = stock-volume
        let modeled = ops.reduce(0) { $0 + $1.removedMM3 }
        guard abs(modeled-removed) <= max(1e-5,volume*1e-7) else {
            throw MCPFailure("Operation volumes do not reconcile with the verified plate. Check intersecting cuts.")
        }
        let setups = ["Prep","Top","Bottom"].filter { side in ops.contains { $0.side == side } }
        if setups.contains("Top") && setups.contains("Bottom") {
            warnings.append("Flip for the bottom face. Re-establish the datum before cutting.")
        }
        let inspection = try TurningSetup.inspect(readings, dimensions: dimensions)
        return Report(machine:m,widthMM:w,heightMM:h,thicknessMM:thick,stockVolumeMM3:stock,removalMM3:removed,
                      setups:setups,warnings:warnings,operations:ops,dimensions:dimensions,inspection:inspection,
                      scope:"Circular milling with a centre-cutting flat end mill and a separate countersink. Shared reach and flute limits. Jaws along ±Y. Coordinates stay in the original top frame. Review workholding, paths and feeds separately. No machine code.")
    }
}

extension MacCadMCP {
    static var millMachine: Object {
        let keys = ["travelXMM","travelYMM","travelZMM","stockXMM","stockYMM","stockZMM","cutterMM","fluteMM",
                    "reachMM","holderMM","sinkMM","angleDegrees","jawHeightMM","jawWidthMM"]
        return modelingObject(Dictionary(uniqueKeysWithValues: keys.map { ($0,number) }), requiring:keys)
    }
    static var exportMillTool: Tool {
        tool("export_mill", "Export a printable offline mill, stock-removal and inspection sheet for a verified rectangular plate. Use machine and readings as in recognize_plate. Omitting machine uses illustrative tooling. Coordinates in mm in the top view, including bottom operations. No machine code.",
             ["revision":integer,"body":string,"costing":costingInput,"machine":millMachine,"readings":readingInput,"path":string,"overwrite":boolean],
             requiring:["revision","body","path"])
    }
    func millReport(_ args: Arguments, _ verified: VerifiedPlate) throws -> MillSetup.Report {
        try MillSetup.plan(verified.plate,volume:verified.volume,
                           machine:args.optional("machine") ?? MillSetup.sample(verified.plate),
                           readings:args.optional("readings") ?? []).quoted(args.optional("costing") ?? .init())
    }
    func exportMill(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let url = try args.path(extensions:["html"])
        let overwrite = try args.optional("overwrite") ?? false
        let verified = try await verifiedPlate(args,in:window.sceneDocument)
        let report = try millReport(args,verified)
        let part = verified.source.part
        let revision = part.package.manifest.revision
        let name = part.package.manifest.bodies.first { $0.id == verified.id }?.name ?? "Fixture"
        let data = try ShopSheet.encode(report, title:name, reference:"\(verified.id.description) · Rev \(revision)")
        try await withModelExportTicket(in:window) { ticket in
            try verified.source.validate()
            try await STEPDestination.write(to:url,replacingExisting:overwrite,beforeReplacement:{ try ticket.validate() }) { staged in
                try data.write(to:staged)
            }
        }
        return ["path":url.path,"body":verified.id.description,"revision":revision,"shop":try json(report)]
    }
}

enum ShopSheet {
    static func encode<T: Encodable>(_ plan: T, title: String, reference: String) throws -> Data {
        guard let resource = Bundle.main.url(forResource:"ShopExplorer",withExtension:"html") else {
            throw MCPFailure("The shop sheet template is unavailable.")
        }
        let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan))
        let encoded = try JSONSerialization.data(withJSONObject:["title":title,"reference":reference,"shop":raw])
        let html = try String(contentsOf:resource,encoding:.utf8)
            .replacingOccurrences(of:"__NONCE__",with:UUID().uuidString)
            .replacingOccurrences(of:"__STUDY_DATA__",with:encoded.base64EncodedString())
        return Data(html.utf8)
    }
}

struct ShopSave<T: Encodable>: View {
    let report: T
    let title: String
    @State private var issue: String?
    var body: some View {
        Button("Save Sheet…",systemImage:"doc.badge.arrow.up") {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.html]
            panel.nameFieldStringValue = title + ".html"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                let bytes = try ShopSheet.encode(report,title:title,reference:"Local setup · \(Date.now.formatted())")
                try bytes.write(to:url,options:.atomic)
            } catch { issue = error.localizedDescription }
        }.alert("Sheet unavailable",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
}

/// Keep named machine profiles on this Mac. A new part still starts with
/// illustrative tooling so loading a previous job is always explicit.
struct ShopProfiles<T: Codable>: View {
    @Binding var machine: T
    let sample: T
    @State private var name = ""
    @AppStorage("shop.profiles.v1") private var stored = Data()
    private var profiles: [String:Data] { (try? JSONDecoder().decode([String:Data].self,from:stored)) ?? [:] }
    private var key: String { String(describing:T.self) + "/" + name.trimmingCharacters(in:.whitespaces) }
    var body: some View {
        HStack {
            TextField("Profile name",text:$name).textFieldStyle(.roundedBorder)
            Menu("Profiles") {
                Button("Sample") { machine = sample; name = "" }
                let prefix = String(describing:T.self) + "/"
                ForEach(profiles.keys.filter { $0.hasPrefix(prefix) }.sorted(),id:\.self) { title in
                    Button(String(title.dropFirst(prefix.count))) {
                        if let data = profiles[title], let value = try? JSONDecoder().decode(T.self,from:data) {
                            machine = value
                            name = String(title.dropFirst(prefix.count))
                        }
                    }
                }
                Divider()
                Button(profiles[key] == nil ? "Save profile" : "Update profile") {
                    var all = profiles
                    all[key] = try? JSONEncoder().encode(machine)
                    if let data = try? JSONEncoder().encode(all) { stored = data }
                }.disabled(name.trimmingCharacters(in:.whitespaces).isEmpty || name.utf8.count > 80)
                Button("Remove profile") {
                    var all = profiles
                    all[key] = nil
                    if let data = try? JSONEncoder().encode(all) { stored = data }
                }.disabled(profiles[key] == nil)
            }.fixedSize()
        }
    }
}

struct StockPlayback: View {
    @Binding var progress: Double
    let count: Int
    @State private var playing = false
    var body: some View {
        HStack {
            Button(playing ? "Pause" : "Play cuts",systemImage:playing ? "pause.fill" : "play.fill") {
                if progress >= Double(count) { progress = 0 }
                playing.toggle()
            }.frame(minWidth:90)
            Slider(value:$progress,in:0...Double(max(1,count)),onEditingChanged:{ if $0 { playing = false } })
                .accessibilityLabel("Material removed by operation")
            Text("\(Int(ceil(progress))) / \(count)").monospacedDigit()
        }
        .task(id:playing) {
            guard playing else { return }
            let start = ContinuousClock.now
            let initial = progress
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(33)) } catch { return }
                let time = start.duration(to:.now).components
                let seconds = Double(time.seconds) + Double(time.attoseconds)/1e18
                progress = min(Double(count), initial + seconds * min(3, max(0.7,Double(count)/16)))
                if progress >= Double(count) { playing = false; return }
            }
        }.disabled(count == 0)
    }
}

struct MillPanel: View {
    @State private var rates = ShopEstimate.Rates()
    let plate: PlateRecipe
    let volume: Double
    @Environment(\.dismiss) private var dismiss
    @State private var machine: MillSetup.Machine
    @State private var progress: Double
    @State private var dimension = "thickness"
    @State private var actual: Double
    @State private var tolerance = 0.02
    @State private var readings = [TurningSetup.Reading]()

    init(plate: PlateRecipe, volume: Double) {
        self.plate = plate
        self.volume = volume
        let sample = MillSetup.sample(plate)
        _machine = State(initialValue: sample)
        _actual = State(initialValue: plate.size.z)
        _progress = State(initialValue: Double((try? MillSetup.plan(plate,volume:volume,machine:sample))?.operations.count ?? 0))
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title,value:value,format:.number.precision(.fractionLength(0...5)))
                .textFieldStyle(.roundedBorder).labelsHidden().frame(width:76)
        }
    }

    private var setup: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:7) {
                ShopProfiles(machine:$machine,sample:MillSetup.sample(plate))
                Text("Travel and stock · mm").font(.headline)
                field("Travel X",$machine.travelXMM)
                field("Travel Y",$machine.travelYMM)
                field("Travel Z",$machine.travelZMM)
                field("Stock X",$machine.stockXMM)
                field("Stock Y",$machine.stockYMM)
                field("Stock Z",$machine.stockZMM)
                SelectBlank { pitch in
                    if let chosen = try? BlankSelection.mill(machine,for:plate,pitch:pitch) { machine = chosen }
                }
                Divider()
                Text("Tooling and workholding").font(.headline)
                field("End mill Ø",$machine.cutterMM)
                field("Flute length",$machine.fluteMM)
                field("Reach",$machine.reachMM)
                field("Holder Ø",$machine.holderMM)
                field("Countersink Ø",$machine.sinkMM)
                field("Included angle °",$machine.angleDegrees)
                field("Jaw height",$machine.jawHeightMM)
                field("Jaw width",$machine.jawWidthMM)
            }.padding(.trailing,8)
        }.frame(width:224)
    }

    private func drawing(_ report: MillSetup.Report) -> some View {
        Canvas { ctx, size in
            let scale = min((size.width-40)/machine.stockXMM,(size.height-34)/(machine.stockYMM+2*machine.jawWidthMM))
            let center = CGPoint(x:size.width/2,y:size.height/2)
            func rect(_ w: Double, _ h: Double) -> CGRect {
                CGRect(x:center.x-w*scale/2,y:center.y-h*scale/2,width:w*scale,height:h*scale)
            }
            let stock = rect(machine.stockXMM,machine.stockYMM)
            let part = rect(plate.size.x,plate.size.y)
            let face = report.operations.first?.side == "Prep" ? min(1,progress) : 1
            let billet = stock.insetBy(dx:(stock.width-part.width)*face/2,dy:(stock.height-part.height)*face/2)
            ctx.stroke(Path(stock),with:.color(.orange),style:StrokeStyle(lineWidth:1,dash:[4,3]))
            ctx.fill(Path(billet),with:.linearGradient(Gradient(colors:[Color(red:0.57,green:0.75,blue:0.82),Color(red:0.22,green:0.42,blue:0.56)]),startPoint:billet.origin,endPoint:CGPoint(x:billet.maxX,y:billet.maxY)))
            let jaw = machine.jawWidthMM*scale
            for y in [billet.minY-jaw,billet.maxY] where machine.jawHeightMM > 0 {
                ctx.fill(Path(CGRect(x:billet.minX,y:y,width:billet.width,height:jaw)),with:.color(.white.opacity(0.2)))
            }
            for op in report.operations {
                let stage = max(0,min(1,progress-Double(op.id-1))) * Double(op.centers.count)
                for (index,p) in op.centers.enumerated() {
                    let fraction = min(1,max(0,stage-Double(index)))
                    let r = op.diameterMM*scale/2
                    let x = part.minX+p.x*scale, y = part.maxY-p.y*scale
                    let circle = CGRect(x:x-r,y:y-r,width:2*r,height:2*r)
                    let path = Path(ellipseIn:circle)
                    let active = Int(ceil(progress)) == op.id
                    if fraction > 0 {
                        let cut = Path(ellipseIn:circle.insetBy(dx:r*(1-fraction),dy:r*(1-fraction)))
                        if op.kind.contains("Counter") {
                            ctx.stroke(cut,with:.color(.white.opacity(0.85)),lineWidth:2)
                        } else {
                            ctx.fill(cut,with:.color(op.kind == "Through bore" ? .black : Color(red:0.14,green:0.24,blue:0.37)))
                        }
                    }
                    ctx.stroke(path,with:.color(active ? .orange : .white.opacity(0.48)),
                               style:StrokeStyle(lineWidth:active ? 2 : 1,dash:op.side == "Bottom" ? [3,2] : []))
                }
            }
        }.background(Color(red:0.04,green:0.09,blue:0.15),in:RoundedRectangle(cornerRadius:9))
        .accessibilityLabel("Top projection. Dashed cuts enter from below. Orange marks the current operation.")
    }

    private func review(_ raw: MillSetup.Report) -> some View {
        let r = (try? raw.quoted(rates)) ?? raw
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Label(r.setups.joined(separator:" → "),systemImage:"square.3.layers.3d").font(.headline)
                Spacer()
                Text("Remove \(r.removalMM3/1000, specifier:"%.2f") cm³")
                SimulateStockButton(setup:.mill(r)).disabled(r.estimate == nil || r.operations.isEmpty)
                ShopCostButton(rates:$rates,estimate:r.estimate)
                ShopSave(report:r,title:"Plate milling").disabled(r.estimate == nil)
            }
            drawing(r).frame(minHeight:165,maxHeight:245).layoutPriority(1)
            StockPlayback(progress:$progress,count:r.operations.count).id(r.operations.count)
            Text("Top datum · dashed entries from below · orange shows the active operation").font(.caption).foregroundStyle(.secondary)
            if !r.warnings.isEmpty { Text(r.warnings.joined(separator:" ")).foregroundStyle(.orange) }
            List {
                ForEach(r.operations) { op in
                    Button { progress = Double(op.id) } label: {
                        VStack(alignment:.leading,spacing:2) {
                            HStack {
                                Text("\(op.id)  \(op.side)").frame(width:90,alignment:.leading)
                                Text(op.kind)
                                Spacer()
                                Text("\(op.centers.count) × Ø\(op.diameterMM.formatted())   ↓ \(op.depthMM.formatted()) mm")
                                    .monospacedDigit().opacity(op.group == 0 ? 0 : 1)
                            }
                            if !op.warnings.isEmpty { Text(op.warnings.joined(separator:" ")).font(.caption).foregroundStyle(.orange) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(Int(ceil(progress)) == op.id ? Color.accentColor : .primary)
                }
            }.frame(minHeight:100)
            HStack {
                Picker("Inspect",selection:$dimension) {
                    ForEach(r.dimensions.keys.sorted(),id:\.self) { Text($0).tag($0) }
                }.onChange(of:dimension) { _,key in actual = r.dimensions[key] ?? 0 }
                field("Actual",$actual).fixedSize()
                field("±",$tolerance).fixedSize()
                Button("Record") {
                    readings.append(.init(dimension:dimension,actualMM:actual,lowerMM: -tolerance,upperMM:tolerance))
                }.disabled(actual < 0 || tolerance < 0 || readings.count >= 256)
                Button("Undo") { _ = readings.popLast() }.disabled(readings.isEmpty)
            }
            if let last = r.inspection.last {
                Text("\(r.inspection.count) readings · Last \(last.reading.dimension) · \(last.deviationMM.formatted()) mm · \(last.passed ? "Within limits" : "Outside limits")")
                    .foregroundStyle(last.passed ? Color.primary : .orange)
            }
            Text(r.scope).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.onChange(of:r.operations.count) { _, count in progress = Double(count) }
    }

    var body: some View {
        VStack {
            HStack {
                Label("Mill setup",systemImage:"wrench.and.screwdriver").font(.title2.bold())
                Spacer()
                Text("Save the sheet to keep readings.").foregroundStyle(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack(alignment:.top,spacing:14) {
                setup
                Divider()
                switch Result(catching:{ try MillSetup.plan(plate,volume:volume,machine:machine,readings:readings) }) {
                case .success(let report): review(report)
                case .failure(let error): Text(error.localizedDescription).frame(maxWidth:.infinity)
                }
            }
        }.padding(16).frame(width:940,height:680).background(Color(nsColor:.windowBackgroundColor))
    }
}

/// A dimensional screen and a transparent time/cost model for verified stock.
/// Prices are in the user's chosen single currency throughout a batch.
struct ShopEstimate: Codable {
    struct Rates: Codable {
        var quantity = 1
        var stockPerCM3 = 0.04
        var hourly = 90.0
        var setupMinutes = 15.0
        var removalCM3PerMinute = 12.0
        var secondsPerStation = 8.0
        var toolingPerBatch = 0.0
    }
    let rates: Rates
    let setupCount, stationCount: Int
    let setupMinutes, cycleMinutes, materialPerPart, machiningPerPart, costPerPart, batchCost: Double
    let review: [String]
    let tooling: [String]
    let screening: String
    let assumptions: String

    init(stock: Double, removal: Double, setups: Int, stations: Int,
         rates: Rates, review: [String], tooling: [String], inspectionFailed: Bool) throws {
        guard (1...1_000_000).contains(rates.quantity),
              [rates.stockPerCM3,rates.hourly,rates.setupMinutes,rates.secondsPerStation,rates.toolingPerBatch]
                .allSatisfy({ (0...1e8).contains($0) }),
              (0.000001...1e8).contains(rates.removalCM3PerMinute),
              stock.isFinite, stock > 0, removal.isFinite, removal >= -1e-5, removal <= stock else {
            throw MCPFailure("Use positive stock, 1–1,000,000 parts, a positive removal rate and nonnegative costs and times.")
        }
        self.rates = rates
        self.review = review
        self.tooling = tooling
        screening = inspectionFailed ? "inspectionFailed" : review.isEmpty ? "withinScreen" : "review"
        setupCount = max(1,setups)
        stationCount = stations
        setupMinutes = Double(setupCount) * rates.setupMinutes
        cycleMinutes = max(0,removal) / 1000 / rates.removalCM3PerMinute + Double(stations) * rates.secondsPerStation / 60
        materialPerPart = stock / 1000 * rates.stockPerCM3
        machiningPerPart = cycleMinutes / 60 * rates.hourly
        let count = Double(rates.quantity)
        batchCost = count * (materialPerPart + machiningPerPart) + setupMinutes / 60 * rates.hourly + rates.toolingPerBatch
        costPerPart = batchCost / count
        assumptions = "Illustrative rates in one currency. Full blank per part. One setup per listed side or prep, shared across the batch. Constant removal rate plus station overhead. Review fixtures, approach, feeds, scrap and finishing before quoting."
    }
}

extension MillSetup.Report {
    func quoted(_ rates: ShopEstimate.Rates) throws -> Self {
        var copy = self
        let features = operations.filter { $0.group != 0 }
        let drills = features.filter { $0.kind != "Countersink" }
        var tools = [String]()
        if let maxDiameter = drills.map(\.diameterMM).min() {
            let depth = drills.map(\.depthMM).max() ?? 0
            tools.append("Center-cutting end mill up to Ø\(StudySheet.number(maxDiameter)) mm. Allow at least \(StudySheet.number(depth)) mm flute and additional holder clearance.")
        }
        if let sink = features.filter({ $0.kind == "Countersink" }).map(\.diameterMM).max() {
            tools.append("Countersink capacity ≥ Ø\(StudySheet.number(sink)) mm. Match each specified included angle.")
        }
        if operations.contains(where:{ $0.group == 0 }) { tools.append("Face and square the blank before cutting pockets.") }
        let concerns = warnings + operations.flatMap { op in op.warnings.map { "Step \(op.id) · " + $0 } }
        let stations = operations.reduce(0) { $0 + max(1,$1.centers.count) }
        copy.estimate = try ShopEstimate(stock:stockVolumeMM3,removal:removalMM3,setups:setups.count,stations:stations,
                                         rates:rates,review:concerns,tooling:tools,inspectionFailed:inspection.contains{ !$0.passed })
        return copy
    }
}

extension TurningSetup.Report {
    func quoted(_ rates: ShopEstimate.Rates) throws -> Self {
        var copy = self
        var tools = [String]()
        if operations.contains(where:{ $0.operation.hasPrefix("Turn") }) { tools.append("External turning tool for lands and tapers.") }
        if let groove = operations.filter({ $0.operation == "Groove" }).map({ $0.endMM - $0.startMM }).min() {
            tools.append("Grooving insert no wider than \(StudySheet.number(groove)) mm.")
        }
        let bores = operations.filter { $0.operation.hasPrefix("Bore") }
        if let diameter = bores.map({ min($0.firstDiameterMM,$0.lastDiameterMM) }).min() {
            tools.append("Boring bar smaller than Ø\(StudySheet.number(diameter)) mm. Check entry through narrower lands.")
        }
        let length = operations.map(\.endMM).max() ?? 0
        let approach = operations.map { op -> Double in
            switch op.side {
            case "Left": return op.endMM
            case "Right": return length - op.startMM
            default: return min(op.endMM, length - op.startMM)
            }
        }.max() ?? 0
        tools.append("Allow at least \(StudySheet.number(approach)) mm reach for the listed approaches. Check unresolved cuts and chuck projection.")
        let sides = Set(operations.map(\.side).filter { $0 != "Review" })
        copy.estimate = try ShopEstimate(stock:stockVolumeMM3,removal:removalMM3,setups:sides.count,stations:operations.count,
                                         rates:rates,review:warnings,tooling:tools,inspectionFailed:inspection.contains{ !$0.passed })
        return copy
    }
}

extension MacCadMCP {
    static var costingInput: Object {
        let fields = ["stockPerCM3","hourly","setupMinutes","removalCM3PerMinute","secondsPerStation","toolingPerBatch"]
        var shape = Dictionary(uniqueKeysWithValues:fields.map { ($0,number) })
        shape["quantity"] = integer
        return modelingObject(shape, requiring:fields + ["quantity"])
    }
}

struct ShopCostButton: View {
    @Binding var rates: ShopEstimate.Rates
    let estimate: ShopEstimate?
    @State private var showing = false

    var body: some View {
        Button("Estimate…",systemImage:"sum") { showing = true }
            .popover(isPresented:$showing) {
                VStack(alignment:.leading, spacing:9) {
                    Text("Tools & batch cost").font(.title2.bold())
                    Grid(alignment:.leading) {
                        GridRow {
                            Text("Quantity")
                            TextField("Quantity",value:$rates.quantity,format:.number).labelsHidden().frame(width:100)
                        }
                        rate("Blank per cm³",$rates.stockPerCM3)
                        rate("Shop per hour",$rates.hourly)
                        rate("Setup per side · min",$rates.setupMinutes)
                        rate("Removal · cm³/min",$rates.removalCM3PerMinute)
                        rate("Per station · s",$rates.secondsPerStation)
                        rate("Tooling per batch",$rates.toolingPerBatch)
                    }.textFieldStyle(.roundedBorder)
                    if let e = estimate {
                        Divider()
                        Text("Per part  \(e.costPerPart, specifier:"%.2f")    ·    Batch  \(e.batchCost, specifier:"%.2f")")
                            .font(.headline).monospacedDigit().foregroundStyle(.tint)
                        Text("\(e.setupCount) setups · \(e.stationCount) stations · \(e.cycleMinutes, specifier:"%.2f") min per part")
                        if e.screening != "withinScreen" {
                            Text(e.screening == "inspectionFailed" ? "Inspection failed" : "Review the setup warnings before quoting.").foregroundStyle(.orange)
                        }
                        ForEach(e.tooling,id:\.self) { Text($0).font(.callout) }
                        Text(e.assumptions).foregroundStyle(.secondary).font(.caption)
                    } else { Text("Check rates and quantity.").foregroundStyle(.orange) }
                    Button("Reset rates") { rates = .init() }
                }.padding(16).frame(width:390).fixedSize(horizontal:false,vertical:true)
            }
    }

    private func rate(_ title:String, _ binding:Binding<Double>) -> some View {
        GridRow {
            Text(title)
            TextField(title,value:binding,format:.number).labelsHidden().frame(width:100)
        }
    }
}
