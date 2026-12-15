import MacCadCore
import MacCadSketch
import SwiftUI

extension SceneDocument {
    var canRecoverSolid: Bool { canReviewDesign && !part.active.isEmpty }
}

struct SolidRecoverySheet: View {
    enum Kind { case turning, plate }
    enum Analysis {
        case turning(MacCadMCP.InspectedTurning)
        case plate(MacCadMCP.VerifiedPlate)
    }
    let kind: Kind
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let finish: (Analysis?, Bool) -> Void
    @State private var showMill = false
    @State private var chosen: CADID?
    @State private var linked = true
    @State private var inferCircles = true
    @State private var inspected: Analysis?
    @State private var completed: String?
    @State private var issue: String?

    private var bodies: [BodyRecord] {
        document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }
    }

    private var selection: CADID? {
        if let id = chosen ?? document.selectedBody, document.part.active[id] != nil { return id }
        return bodies.first(where: \.visible)?.id ?? bodies.first?.id
    }

    private var request: String {
        let options = kind == .plate ? "\(linked)/\(inferCircles)" : ""
        return "\(document.part.evaluationID)/\(selection?.description ?? "")/\(options)"
    }

    private var verified: Analysis? { completed == request ? inspected : nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.title).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(kind == .plate ? "Recover Plate" : "Recover Turning").font(.title2.weight(.semibold))
                    Text(kind == .plate ? "Inspect the blank and its drilling layouts." : "Find the dimensions behind a turned solid.").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Body", selection: Binding(get: { selection }, set: { chosen = $0 })) {
                    ForEach(bodies) { body in
                        Text(body.name + (body.visible ? "" : " (hidden)")).tag(Optional(body.id))
                    }
                }.frame(maxWidth: 310)
            }.padding(18)
            Divider()
            if let verified {
                switch verified {
                case .turning(let turned):
                    TurningSection(profile: turned.profile(linked: linked), volume: turned.turning.volume).id(turned.body.id)
                case .plate(let recovered):
                    PlateLayoutView(plate: recovered.plate).id(recovered.id)
                        .sheet(isPresented:$showMill) { MillPanel(plate:recovered.plate,volume:recovered.volume) }
                }
            } else if let issue {
                ContentUnavailableView(kind == .plate ? "Plate unavailable" : "Section unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(issue + (kind == .plate
                                          ? "\nChoose rectangular stock drilled from one or both broad faces."
                                          : "\nChoose a coaxial solid with straight tapers and shoulders.")))
            } else {
                ProgressView(kind == .plate ? "Rebuilding and comparing the solids…" : "Checking section against the source…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 14) {
                if kind == .plate {
                    Toggle("Link margins", isOn: $linked)
                        .help("Keep mirrored rows and columns equally far from opposite edges.")
                    Toggle("Infer bolt circles", isOn: $inferCircles)
                        .help("Give regular centered groups of five or more holes a pitch diameter and phase.")
                } else {
                    Toggle("Link equal lands", isOn: $linked)
                        .help("Equal outer diameters share one parameter. Equal bores form a separate group. Corners stay independent.")
                }
                Spacer()
                if kind == .plate {
                    Button("Plan Mill Setup…",systemImage:"wrench.and.screwdriver") { showMill = true }
                        .disabled(verified == nil)
                } else {
                    Text("The preview opens in a new document.").font(.callout).foregroundStyle(.secondary)
                }
                Button("Cancel") { finish(nil, linked) }.keyboardShortcut(.cancelAction)
                Button("Preview Copy") {
                    if let verified { finish(verified, linked) }
                }.disabled(verified == nil || !document.canRecoverSolid).keyboardShortcut(.defaultAction)
            }.padding(16)
        }
        .environment(\.machiningSource, (bodies.first { $0.id == selection }?.name ?? "Part") + "   /   Rev \(document.part.package.manifest.revision)")
        .frame(minWidth: 760, minHeight: 510)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: request) {
            let key = request
            inspected = nil
            issue = nil
            guard let selection else { issue = "No current solid."; return }
            var args: MacCadMCP.Object = ["revision": document.part.package.manifest.revision, "body": selection.description]
            do {
                let result: Analysis
                switch kind {
                case .turning:
                    result = .turning(try await client.inspectTurning(.init(values: args), in: document))
                case .plate:
                    args["linkMargins"] = linked
                    args["inferCircles"] = inferCircles
                    result = .plate(try await client.verifiedPlate(.init(values: args), in: document))
                }
                try Task.checkCancellation()
                guard key == request else { return }
                inspected = result
                completed = key
            } catch {
                if !Task.isCancelled, key == request { issue = error.localizedDescription }
            }
        }
    }
}

/// Use the same transform to draw and pick either half of the section.
struct TurningPlot {
    let x0, cy, scale: CGFloat
    let vertices: [CGPoint]

    init(_ profile: TurningProfile, size: CGSize) {
        let length = profile.points.map(\.x).max() ?? 0, radius = profile.points.map(\.y).max() ?? 0
        let k = length > 0 && radius > 0 ? max(0, min((size.width - 32) / length, (size.height - 32) / (radius * 2))) : 0
        let start = (size.width - length * k) / 2
        scale = k
        x0 = start
        cy = size.height / 2
        vertices = profile.points.map { CGPoint(x: start + $0.x * k, y: $0.y * k) }
    }

    func pick(_ location: CGPoint, rows: [TurningProfile.Dimension]) -> Int? {
        guard scale > 0 else { return nil }
        let x = location.x, y = abs(location.y - cy)
        var nearest: Int?, distance = 12.0
        for row in rows {
            let group = Set(row.indices)
            for i in row.indices {
                let a = vertices[i], next = (i + 1) % vertices.count
                // A shared coordinate spans a vertical shoulder or horizontal
                // land. An independent chamfer tip has only a point target.
                let b = group.contains(next) ? vertices[next] : a
                let dx = x - min(max(x, min(a.x, b.x)), max(a.x, b.x))
                let dy = y - min(max(y, min(a.y, b.y)), max(a.y, b.y))
                let d = hypot(dx, dy)
                if d < distance {
                    distance = d
                    nearest = hypot(x - b.x, y - b.y) < hypot(x - a.x, y - a.y) ? next : i
                }
            }
        }
        return nearest
    }
}

private struct TurningSection: View {
    let profile: TurningProfile
    let volume: Double
    @State private var stations = false
    @State private var shop = false
    @State private var vertex: Int?

    private static let gold = Color(red: 1, green: 0.74, blue: 0.3)
    private static let ice = Color(red: 0.54, green: 0.88, blue: 0.99)

    var body: some View {
        let rows = profile.dimensions(stationsOnly: stations)
        let repeated = rows.filter { $0.id.hasPrefix("land_") && $0.indices.count > 2 }
        let focus = rows.first { $0.indices.contains(vertex ?? -1) }
            ?? repeated.max { $0.value < $1.value } ?? rows.first
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Dimensions", selection: $stations) {
                    Text("Diameters").tag(false)
                    Text("Stations").tag(true)
                }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 12).padding(.top, 14)
                ScrollViewReader { proxy in
                    List(rows, selection: Binding<String?>(get: { focus?.id }, set: { id in
                        if id != focus?.id { vertex = rows.first { $0.id == id }?.indices.first }
                    })) { row in
                        HStack {
                            Text(row.title)
                            Spacer()
                            Text((stations ? "" : "Ø ") + mm(row.value)).monospacedDigit()
                        }.padding(.vertical, 3).tag(row.id)
                    }.listStyle(.sidebar)
                    .onChange(of: focus?.id, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
                        if vertex == nil { vertex = focus?.indices.first }
                    }
                }
                Button("Plan Lathe Setup…",systemImage:"wrench.and.screwdriver") { shop = true }
                    .padding(.horizontal,12).padding(.bottom,12)
                    .sheet(isPresented:$shop) { TurningSetupSheet(profile:profile,volume:volume) }
            }.frame(width: 214)
            Divider()
            if let focus {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Verified section", systemImage: "checkmark.seal.fill")
                            .font(.headline).foregroundStyle(Self.ice)
                        Spacer()
                        Text("\(profile.points.count) edges   /   \(profile.stations.count + profile.diameters.count) parameters")
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    GeometryReader { area in
                        let plot = TurningPlot(profile, size: area.size)
                        diagram(focus, plot: plot)
                            .contentShape(Rectangle())
                            .onTapGesture { point in
                                if let hit = plot.pick(point, rows: rows) { vertex = hit }
                            }
                            .help(stations ? "Click a shoulder or corner to find its station." : "Click a land, bore or corner to find its diameter.")
                    }
                    HStack(alignment: .lastTextBaseline) {
                        Text(focus.title).font(.title3.weight(.medium))
                        Text((stations ? "X " : "Ø ") + mm(focus.value) + " mm")
                            .font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(Self.gold)
                        Spacer()
                        Text(focus.id).font(.system(.callout, design: .monospaced)).foregroundStyle(Self.ice).textSelection(.enabled)
                    }
                    Divider().overlay(.white.opacity(0.15))
                    HStack {
                        Text("Length  " + mm(profile.points.map(\.x).max() ?? 0) + " mm")
                        Spacer()
                        Text("Volume  " + volume.formatted(.number.precision(.fractionLength(2))) + " mm³")
                    }.monospacedDigit().foregroundStyle(.white.opacity(0.75))
                }
                .foregroundStyle(.white).padding(20)
                .background(LinearGradient(colors: [Color(red: 0.06, green: 0.13, blue: 0.21),
                                                     Color(red: 0.03, green: 0.07, blue: 0.12)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
    }

    private func mm(_ x: Double) -> String {
        x.formatted(.number.precision(.fractionLength(0...6)))
    }

    private func diagram(_ focus: TurningProfile.Dimension, plot: TurningPlot) -> some View {
        Canvas { context, size in
            let width = size.width, height = size.height
            guard plot.scale > 0 else { return }
            let cy = plot.cy
            func line(_ a: CGPoint, _ b: CGPoint) -> Path {
                var p = Path()
                p.move(to: a)
                p.addLine(to: b)
                return p
            }
            var grid = Path()
            for x in stride(from: 0.0, to: width, by: 20.0) {
                grid.addPath(line(CGPoint(x: x, y: 0), CGPoint(x: x, y: height)))
            }
            for y in stride(from: cy.truncatingRemainder(dividingBy: 20), to: height, by: 20.0) {
                grid.addPath(line(CGPoint(x: 0, y: y), CGPoint(x: width, y: y)))
            }
            context.stroke(grid, with: .color(.white.opacity(0.065)), lineWidth: 0.65)
            let axis = line(CGPoint(x: 0, y: cy), CGPoint(x: width, y: cy))
            context.stroke(axis, with: .color(Self.ice.opacity(0.72)), style: .init(lineWidth: 1, dash: [14, 4, 3, 4]))
            let selected = Set(focus.indices)
            for side in [-1.0, 1.0] {
                let vertices = plot.vertices.map { CGPoint(x: $0.x, y: cy + $0.y * side) }
                var section = Path()
                section.addLines(vertices)
                section.closeSubpath()
                context.fill(section, with: .color(Self.ice.opacity(0.15)))
                var clipped = context
                clipped.clip(to: section)
                var hatch = Path()
                for x in stride(from: -height, to: width, by: 8.0) {
                    hatch.addPath(line(CGPoint(x: x, y: height), CGPoint(x: x + height, y: 0)))
                }
                clipped.stroke(hatch, with: .color(Self.ice.opacity(0.34)), lineWidth: 0.8)
                context.stroke(section, with: .color(Self.ice), lineWidth: 1.55)
                for i in selected {
                    let next = (i + 1) % vertices.count, p = vertices[i]
                    if selected.contains(next) {
                        context.stroke(line(p, vertices[next]), with: .color(Self.gold), lineWidth: 4)
                    }
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(Self.gold))
                }
            }
            if focus.isStation {
                let x = plot.x0 + focus.value * plot.scale
                context.stroke(line(CGPoint(x: x, y: 0), CGPoint(x: x, y: height)),
                               with: .color(Self.gold), style: .init(lineWidth: 1, dash: [5, 4]))
            }
        }
        .accessibilityLabel("Axial section, highlighted \(focus.title), \(mm(focus.value)) millimeters")
    }
}

struct TurningSetupSheet: View {
    @State private var rates = ShopEstimate.Rates()
    @State private var progress: Double
    let profile: TurningProfile
    let volume: Double
    @Environment(\.dismiss) private var dismiss
    @State private var tooling: TurningSetup.Tooling
    @State private var dimension: String
    @State private var actual: Double
    @State private var tolerance = 0.02
    @State private var readings: [TurningSetup.Reading] = []

    init(profile: TurningProfile, volume: Double) {
        self.profile = profile
        self.volume = volume
        let sample = TurningSetup.sample(profile)
        _tooling = State(initialValue:sample)
        _progress = State(initialValue:Double((try? TurningSetup.plan(profile,volume:volume,tooling:sample))?.operations.count ?? 0))
        let key = profile.diameters.keys.sorted().first ?? ""
        _dimension = State(initialValue:key)
        _actual = State(initialValue:profile.diameters[key] ?? 0)
    }

    private func field(_ name: String, _ binding: Binding<Double>) -> some View {
        LabeledContent(name) {
            TextField(name,value:binding,format:.number.precision(.fractionLength(0...5)))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width:85)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("Lathe setup",systemImage:"wrench.and.screwdriver").font(.title2.bold())
                Text("Millimeters").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack(alignment:.top,spacing:18) {
                VStack(alignment:.leading,spacing:8) {
                    ShopProfiles(machine:$tooling,sample:TurningSetup.sample(profile))
                    Text("Machine and stock").font(.headline)
                    field("Swing",$tooling.swingMM)
                    field("Centers",$tooling.betweenCentersMM)
                    field("Stock Ø",$tooling.stockDiameterMM)
                    field("Stock length",$tooling.stockLengthMM)
                    SelectBlank { pitch in
                        if let chosen = try? BlankSelection.lathe(tooling,for:profile,pitch:pitch) { tooling = chosen }
                    }
                    Divider()
                    field("Insert width",$tooling.toolWidthMM)
                    field("Bar Ø",$tooling.barDiameterMM)
                    field("Reach",$tooling.reachMM)
                    Divider()
                    Text("Inspect a dimension").font(.headline)
                    let targets = profile.diameters.merging(profile.stations) { first,_ in first }
                    Picker("Dimension",selection:$dimension) {
                        ForEach(targets.keys.sorted(),id:\.self) { key in
                            Text(key).tag(key)
                        }
                    }.labelsHidden().onChange(of:dimension) { _,key in actual = targets[key] ?? 0 }
                    field("Actual",$actual)
                    field("Limit ±",$tolerance)
                    HStack {
                        Button("Record") {
                            readings.append(.init(dimension:dimension,actualMM:actual,lowerMM: -tolerance,upperMM:tolerance))
                        }.disabled(actual < 0 || tolerance < 0 || readings.count >= 256)
                        Button("Undo reading") { _ = readings.popLast() }.disabled(readings.isEmpty)
                    }
                }.frame(width:216)
                Divider()
                if let raw = try? TurningSetup.plan(profile,volume:volume,tooling:tooling,readings:readings) {
                    let report = (try? raw.quoted(rates)) ?? raw
                    VStack(alignment:.leading,spacing:8) {
                        HStack {
                            SimulateStockButton(setup:.lathe(report)).disabled(report.estimate == nil)
                            ShopCostButton(rates:$rates,estimate:report.estimate)
                            ShopSave(report:report,title:"Lathe setup").disabled(report.estimate == nil)
                            Text("Remove \((report.removalMM3/1000).formatted(.number.precision(.fractionLength(1)))) cm³").font(.headline)
                        }
                        StockPlayback(progress:$progress,count:report.operations.count)
                        Canvas { context,size in
                            let scale = min((size.width-18)/tooling.stockLengthMM,(size.height-16)/tooling.stockDiameterMM)
                            let cy = size.height/2
                            let x = (size.width-tooling.stockLengthMM*scale)/2
                            let radius = tooling.stockDiameterMM*scale/2
                            let blank = CGRect(x:x,y:cy-radius,width:tooling.stockLengthMM*scale,height:2*radius)
                            context.stroke(Path(blank),with:.color(.orange.opacity(0.6)),style:StrokeStyle(lineWidth:1,dash:[4,3]))
                            let length = profile.points.map(\.x).max() ?? 0
                            context.drawLayer { layer in
                                let faced = CGRect(x:x,y:cy-radius,width:length*scale,height:2*radius)
                                layer.fill(Path(faced),with:.color(.accentColor.opacity(0.7)))
                                layer.blendMode = .destinationOut
                                for (index,op) in report.operations.enumerated() {
                                    let t = min(1,max(0,progress-Double(index)))
                                    guard t > 0 else { break }
                                    let outer = !op.operation.hasPrefix("Bore")
                                    let from = op.side == "Right" ? 1.0 : 0
                                    let to = from == 1 ? 1-t : t
                                    func point(_ u: Double, _ side: Double) -> CGPoint {
                                        let station = op.startMM + (op.endMM-op.startMM)*u
                                        let d = op.firstDiameterMM + (op.lastDiameterMM-op.firstDiameterMM)*u
                                        return CGPoint(x:x+station*scale,y:cy+side*d*scale/2)
                                    }
                                    for side in [-1.0,1.0] {
                                        let a = point(from,side), b = point(to,side), edge = outer ? cy+side*radius : cy
                                        var waste = Path()
                                        waste.addLines([a,b,CGPoint(x:b.x,y:edge),CGPoint(x:a.x,y:edge)])
                                        waste.closeSubpath()
                                        layer.fill(waste,with:.color(.black))
                                    }
                                }
                            }
                            for side in [-1.0,1.0] {
                                let vertices = profile.points.map { CGPoint(x:x+$0.x*scale,y:cy+side*$0.y*scale) }
                                var part = Path()
                                part.addLines(vertices)
                                part.closeSubpath()
                                // Overlay the finished section for comparison at every operation.
                                context.stroke(part,with:.color(.primary),lineWidth:1)
                                let selected = report.operations.indices.contains(Int(ceil(progress))-1)
                                    ? report.operations[Int(ceil(progress))-1].id : 0
                                if selected > 0 && selected <= vertices.count {
                                    var edge = Path()
                                    edge.addLines([vertices[selected-1],vertices[selected%vertices.count]])
                                    context.stroke(edge,with:.color(.orange),lineWidth:4)
                                }
                            }
                        }.frame(height:148)
                        if !report.warnings.isEmpty {
                            Text(report.warnings.joined(separator:" · ")).foregroundStyle(.orange).lineLimit(2)
                                .help(report.warnings.joined(separator:"\n"))
                        }
                        List {
                            ForEach(Array(report.inspection.enumerated().reversed()),id:\.offset) { _,entry in
                                Text("\(entry.reading.dimension)   \(entry.reading.actualMM.formatted()) mm   \(entry.passed ? "Within limits" : "Outside limits")")
                                    .foregroundStyle(entry.passed ? Color.primary : .orange)
                            }
                            ForEach(report.operations) { op in
                                Button {
                                    progress = Double((report.operations.firstIndex { $0.id == op.id } ?? 0)+1)
                                } label: {
                                    HStack {
                                        Text(op.side).frame(width:58,alignment:.leading)
                                        Text(op.operation)
                                        Spacer()
                                        Text("\(op.startMM.formatted()) – \(op.endMM.formatted())")
                                        if op.issue != nil { Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange) }
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).foregroundStyle(Int(ceil(progress)) == (report.operations.firstIndex { $0.id == op.id } ?? -1)+1 ? Color.accentColor : .primary)
                            }
                        }
                        Text(report.scope + " Save the sheet to keep readings.").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Check the stock diameter and length. Supply a blank large enough to enclose the profile and positive tool sizes.")
                }
            }
        }.padding(18).frame(width:800,height:635).background(Color(nsColor:.windowBackgroundColor))
    }
}
