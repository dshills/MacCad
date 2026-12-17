import MacCadSketch
import UniformTypeIdentifiers
import SwiftUI
import AppKit
import MacCadCore
import simd

private typealias Point3D = SIMD3<Double>

private struct StructuralLoad: Equatable, Sendable {
    enum Alloy: String, CaseIterable {
        case aluminum, steel, titanium, custom
    }
    var axis = 0
    var fixedMax = false
    var force = Point3D(0,0,-500)
    var divisions = 16
    var alloy = Alloy.aluminum
    var young = 69_000.0, poisson = 0.33, yield = 276.0

    var material: StructuralStudy.Material {
        switch alloy {
        case .aluminum: .aluminum
        case .steel: .steel
        case .titanium: .titanium
        case .custom: .init(youngMPa:young,poisson:poisson,yieldMPa:yield)
        }
    }

    func run(_ scene: SolidScene) async throws -> StructuralStudy.Result {
        let worker = Task.detached(priority:.userInitiated) {
            try StructuralStudy.solve(scene,axis:axis,fixedMax:fixedMax,forceN:force,material:material,divisions:divisions)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
}

private struct StructuralPlot {
    enum Field: String, CaseIterable {
        case stress, displacement, safety
        var title: String {
            switch self {
            case .stress: "Von Mises · MPa"
            case .displacement: "Displacement · mm"
            case .safety: "Yield factor"
            }
        }
    }
    struct Face {
        let vertices: [Int]
        let cell: Int
    }
    let name: String
    let result: StructuralStudy.Result
    let faces: [Face]
    let yaw: Double

    init(_ r: StructuralStudy.Result, name: String, axis: Int) {
        self.name = name
        self.result = r
        yaw = axis == 1 ? 1.04 : -0.52
        // Cancel paired faces, leaving only outward-wound facets for drawing.
        let order = [[0,4,6,2],[1,3,7,5],[0,1,5,4],[2,6,7,3],[0,2,3,1],[4,5,7,6]]
        var boundary = [[Int]:Face]()
        for (cell, ids) in r.elements.enumerated() {
            for indices in order {
                let corners = indices.map { ids[$0] }
                let key = corners.sorted()
                if boundary.removeValue(forKey:key) == nil {
                    boundary[key] = Face(vertices:corners,cell:cell)
                }
            }
        }
        faces = boundary.values.sorted { $0.cell < $1.cell || ($0.cell == $1.cell && $0.vertices.lexicographicallyPrecedes($1.vertices)) }
    }
}

private struct StructuralChart: View {
    let plot: StructuralPlot
    let field: StructuralPlot.Field
    let scale, fraction, azimuth, elevation: Double
    private let ink = Color(red:0.045,green:0.078,blue:0.115)
    private let ice = Color(red:0.45,green:0.90,blue:0.94)
    private let muted = Color(red:0.67,green:0.76,blue:0.84)
    private let amber = Color(red:1,green:0.75,blue:0.37)

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x:size.width/800, y:size.height/500)
            draw(&context)
        }.aspectRatio(1.6,contentMode:.fit)
    }

    @MainActor func png() throws -> Data {
        let renderer = ImageRenderer(content:self.frame(width:800,height:500))
        renderer.scale = 2
        guard let cg = renderer.cgImage, let data = NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:]) else {
            throw MCPFailure("The structural map could not be rendered.")
        }
        return data
    }

    private func draw(_ c: inout GraphicsContext) {
        let r = plot.result
        func label(_ s:String,_ x:Double,_ y:Double,_ size:CGFloat,_ color:Color = .white,
                   anchor: UnitPoint = .leading, width:Double = 740) {
            let text = Text(verbatim:s).font(.system(size:size,weight:.semibold,design:.rounded).monospacedDigit()).foregroundColor(color)
            if anchor == .leading {
                c.draw(text,in:CGRect(x:x,y:y-size*0.7,width:width,height:size*1.4))
            } else { c.draw(text,at:CGPoint(x:x,y:y),anchor:anchor) }
        }
        func line(_ a:CGPoint,_ b:CGPoint,_ color:Color,_ w:CGFloat = 1) {
            var path = Path()
            path.move(to:a)
            path.addLine(to:b)
            c.stroke(path,with:.color(color),lineWidth:w)
        }
        func number(_ v:Double) -> String { String(format:"%.4g",v) }
        let rect = CGRect(x:0,y:0,width:800,height:500)
        c.fill(Path(rect),with:.linearGradient(Gradient(colors:[Color(red:0.09,green:0.17,blue:0.24),ink]),
                                             startPoint:CGPoint(x:0,y:0),endPoint:CGPoint(x:380,y:500)))
        label("STATIC LOAD   /   "+plot.name,25,26,14,ice,width:470)
        label("HEXA8    ·    \(r.elements.count) cells    ·    \(r.positions.count) nodes",774,26,12,muted,anchor:.trailing)
        line(CGPoint(x:25,y:45),CGPoint(x:775,y:45),muted.opacity(0.3))
        let right = Point3D(cos(azimuth),sin(azimuth),0)
        let up = Point3D(-sin(azimuth)*sin(elevation),cos(azimuth)*sin(elevation),cos(elevation))
        let view = simd_cross(right,up)
        func project(_ p:Point3D) -> Point3D { [simd_dot(right,p),-simd_dot(up,p),simd_dot(view,p)] }
        let center = r.positions[0]
        var low = Point3D.zero, high = Point3D.zero
        var screen = [Point3D]()
        for i in r.positions.indices {
            let p = project(r.positions[i] - center)
            let delta = project(r.displacements[i]*scale)
            low = simd_min(low,simd_min(p,p+delta))
            high = simd_max(high,simd_max(p,p+delta))
            screen.append(p+delta*fraction)
        }
        let span = high-low, zoom = min(576/span.x,241/span.y)
        let middle = (low+high)*0.5
        func mapped(_ p:Point3D) -> CGPoint {
            CGPoint(x:400+zoom*(p.x-middle.x),y:218+zoom*(p.y-middle.y))
        }
        let points = screen.map(mapped)
        let maximum:Double
        switch field {
        case .stress: maximum = r.maxStressMPa
        case .displacement: maximum = r.maxDisplacementMM
        case .safety: maximum = max(3,r.minSafetyFactor*2)
        }
        func color(_ progress:Double,_ shade:Double = 1) -> Color {
            let t = min(1,max(0,progress))
            return Color(hue:(field == .safety ? t : 1-t)*0.61,saturation:0.83,brightness:shade)
        }
        let ordered = plot.faces.compactMap { face -> (Double,StructuralPlot.Face,Double)? in
            let ids = face.vertices, a = screen[ids[0]], b = screen[ids[1]], d = screen[ids[3]]
            let normal = simd_cross(b-a,d-a)
            guard normal.z < 0 else { return nil }
            let depth = (a.z+b.z+d.z+screen[ids[2]].z)/4
            return (depth,face,0.65-0.35*normal.z/simd_length(normal))
        }.sorted { $0.0 < $1.0 }
        for (_,face,shade) in ordered {
            var path = Path()
            path.addLines(face.vertices.map { points[$0] })
            path.closeSubpath()
            let stress = r.stressMPa[face.cell]*fraction
            let value:Double
            switch field {
            case .stress: value = stress
            case .displacement:
                value = fraction*face.vertices.reduce(0.0) { $0+simd_length(r.displacements[$1]) }/4
            case .safety: value = stress > 0 ? min(maximum,r.yieldMPa/stress) : maximum
            }
            c.fill(path,with:.color(color(value/maximum,shade)))
            c.stroke(path,with:.color(ink.opacity(0.42)),lineWidth:0.65)
        }
        // Draw the at-rest outline in the same camera and scale. Keep only
        // silhouettes by cancelling shared edges of front-facing facets.
        if field == .displacement {
            let initial = r.positions.map { project($0-center) }
            var contour = Set<SIMD2<Int>>()
            for face in plot.faces {
                let ids = face.vertices, a = initial[ids[0]]
                guard simd_cross(initial[ids[1]]-a,initial[ids[3]]-a).z < 0 else { continue }
                for i in 0..<4 {
                    let p = ids[i], q = ids[(i+1)%4]
                    let key = SIMD2(min(p,q),max(p,q))
                    if !contour.insert(key).inserted { contour.remove(key) }
                }
            }
            var path = Path()
            for edge in contour {
                path.move(to:mapped(initial[edge.x]))
                path.addLine(to:mapped(initial[edge.y]))
            }
            c.stroke(path,with:.color(.white.opacity(0.82)),style:StrokeStyle(lineWidth:1.3,dash:[4,3]))
            label("– –  AT REST",25,66,11,muted)
        }
        for id in r.fixed {
            let p = points[id]
            c.fill(Path(ellipseIn:CGRect(x:p.x-2,y:p.y-2,width:4,height:4)),with:.color(ice))
        }
        func centroid(_ ids:[Int]) -> CGPoint {
            mapped(ids.reduce(Point3D.zero) { $0+screen[$1] }/Double(ids.count))
        }
        func badge(_ text:String,_ at:CGPoint,_ color:Color) {
            let width = max(58,Double(text.count)*8+16)
            let x = max(width/2+8,min(792-width/2,at.x))
            let y = max(60,min(371,at.y))
            let rect = CGRect(x:x-width/2,y:y-11,width:width,height:22)
            c.fill(Path(roundedRect:rect,cornerRadius:6),with:.color(ink.opacity(0.94)))
            label(text,x,y,12,color,anchor:.center)
        }
        let pin = centroid(r.fixed)
        let flag = CGPoint(x:pin.x+(pin.x > 400 ? 65 : -65),y:pin.y)
        line(pin,flag,ice,1.5)
        badge("FIXED",flag,ice)
        let contact = centroid(r.loaded)
        let dir = project(simd_normalize(r.forceN))
        let length = hypot(dir.x,dir.y)
        if length > 0.05 {
            let dx = dir.x/length, dy = dir.y/length
            let tail = CGPoint(x:contact.x-48*dx,y:contact.y-48*dy)
            line(tail,contact,amber,3)
            for sign in [-1.0,1.0] {
                line(contact,CGPoint(x:contact.x-10*dx+sign*5*dy,y:contact.y-10*dy-sign*5*dx),amber,3)
            }
            badge(number(simd_length(r.forceN)*fraction)+" N",CGPoint(x:tail.x-15*dx,y:tail.y-15*dy),amber)
        } else {
            badge((dir.z > 0 ? "⊙ " : "⊗ ")+number(simd_length(r.forceN)*fraction)+" N",contact,amber)
        }
        label(field.title,25,395,14)
        for i in 0..<160 {
            c.fill(Path(CGRect(x:217+Double(i)*1.8,y:391,width:2.0,height:9)),with:.color(color(Double(i)/159)))
        }
        label("0",206,395,12,muted,anchor:.trailing)
        label(number(maximum)+(field == .safety ? "+" : ""),516,395,12,muted)
        label("Shape ×"+number(scale),774,395,12,muted,anchor:.trailing)
        line(CGPoint(x:25,y:416),CGPoint(x:775,y:416),muted.opacity(0.3))
        let factor = fraction > 0 ? number(r.minSafetyFactor/fraction) : "∞"
        for (i, pair) in [("PEAK STRESS",number(r.maxStressMPa*fraction)+" MPa"),
                          ("MAX TRAVEL",number(r.maxDisplacementMM*fraction)+" mm"),
                          ("MIN YIELD FACTOR",factor),("GRID VOLUME Δ",String(format:"%+.1f%%",100*r.volumeError))].enumerated() {
            let x = 25+Double(i)*192
            label(pair.0,x,439,11,muted)
            label(pair.1,x,465,19,i == 2 && r.minSafetyFactor < fraction ? amber : .white)
        }
    }
}

extension SceneDocument {
    func openStructuralStudy() {
        guard canStartFeature, let window = NSApp.mainWindow, window.attachedSheet == nil else { return }
        let bodies = part.assembledBodies
        guard let first = bodies.first else { return }
        let selected = bodies.first(where: { $0.id == selectedBody }) ?? first
        let panel = NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        panel.title = "Structural Study"
        panel.contentView = NSHostingView(rootView:StructuralPanel(document:self,choice:selected.id) { [weak panel] in
            guard let panel else { return }
            panel.sheetParent?.endSheet(panel)
        })
        panel.setContentSize(NSSize(width:980,height:610))
        panel.contentMinSize = NSSize(width:780,height:510)
        window.beginSheet(panel) { _ in panel.contentView = nil }
    }
}

private struct StructuralPanel: View {
    @ObservedObject var document: SceneDocument
    @State var choice: CADID
    let close: () -> Void
    @State private var load = StructuralLoad()
    @State private var chart: StructuralPlot?
    @State private var field = StructuralPlot.Field.stress
    @State private var playing = false
    @State private var error: String?
    @State private var scale = 1.0
    @State private var yaw = 0.0
    @State private var pitch = 0.49
    @State private var request = 0
    @State private var busy = false
    @GestureState private var drag = CGSize.zero

    private func numeric(_ name:String, _ value:Binding<Double>) -> some View {
        TextField(name,value:value,format:.number.precision(.fractionLength(0...6)))
            .multilineTextAlignment(.trailing)
    }
    private func invalidate() {
        chart = nil
        error = nil
        playing = false
        if busy { request += 1; busy = false }
    }
    private func run() async {
        guard request > 0, busy else { return }
        let current = request
        defer { if current == request { busy = false } }
        do {
            guard let body = document.part.active[choice].flatMap(document.part.assembledBody) else {
                throw MCPFailure("Choose an active body.")
            }
            let r = try await load.run(body.scene)
            guard current == request, !Task.isCancelled else { return }
            let plot = StructuralPlot(r,name:document.bodyDisplayNames.label(for:choice),axis:load.axis)
            chart = plot
            yaw = plot.yaw
            pitch = 0.49
        } catch { if current == request && !Task.isCancelled { self.error = error.localizedDescription } }
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                Form {
                    StudyBodyPicker(document:document, selection:$choice)
                    Section("End clamp") {
                        Picker("Axis",selection:$load.axis) {
                            Text("X").tag(0)
                            Text("Y").tag(1)
                            Text("Z").tag(2)
                        }.pickerStyle(.segmented)
                        Picker("Fixed",selection:$load.fixedMax) {
                            Text("Min").tag(false)
                            Text("Max").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    Section("Total load at opposite end · N") {
                        numeric("X", $load.force.x)
                        numeric("Y", $load.force.y)
                        numeric("Z", $load.force.z)
                    }
                    Section("Isotropic material") {
                        Picker("Preset",selection:$load.alloy) {
                            ForEach(StructuralLoad.Alloy.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
                        }
                        if load.alloy == .custom {
                            numeric("Young’s modulus · MPa",$load.young)
                            numeric("Poisson ratio",$load.poisson)
                            numeric("Yield · MPa",$load.yield)
                        } else {
                            let m = load.material
                            Text("E \(Int(m.youngMPa)) MPa   ·   ν \(m.poisson, specifier:"%.2f")\nYield \(Int(m.yieldMPa)) MPa")
                                .foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    Stepper("Divisions   \(load.divisions)",value:$load.divisions,in:6...28)
                }.formStyle(.grouped).frame(width:285)
                Divider()
                VStack(spacing:16) {
                    Picker("Field",selection:$field) {
                        ForEach(StructuralPlot.Field.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                    Spacer(minLength:0)
                    if let chart {
                        TimelineView(.animation(minimumInterval:1/24,paused:!playing)) { time in
                            let phase = time.date.timeIntervalSinceReferenceDate * 1.8
                            StructuralChart(plot:chart, field:field,scale:chart.result.defaultScale * scale,
                                            fraction:playing ? 0.5+0.5*cos(phase) : 1,
                                            azimuth:yaw + drag.width/120,
                                            elevation:min(1.48,max(-1.48,pitch+drag.height/140)))
                        }.clipShape(RoundedRectangle(cornerRadius:12))
                         .gesture(DragGesture().updating($drag) { v,s,_ in s = v.translation }.onEnded {
                            yaw += $0.translation.width/120
                            pitch = min(1.48,max(-1.48,pitch+$0.translation.height/140))
                         })
                        HStack {
                            Button(playing ? "Full load" : "Animate load") { playing.toggle() }
                            Text("Auto scale ×\(scale, specifier:"%.1f")")
                            Slider(value:$scale,in:0...3)
                            Button("Export PNG…") { export(chart) }
                        }
                    } else if busy {
                        ProgressView("Solving static load…")
                    } else {
                        Image(systemName:"cube.transparent").font(.system(size:46,weight:.thin)).foregroundStyle(.secondary)
                        Text("Clamp one end and load the other").font(.title3.bold())
                        Text("Choose one closed solid and a world axis. Enter the total force distributed across the opposite end.").foregroundStyle(.secondary)
                    }
                    if let error { Text(error).foregroundStyle(.orange) }
                    Spacer(minLength:0)
                    Text("Linear elastic estimate on a voxel grid. Small details may disappear. Refine the grid and compare results before relying on trends. Drag to orbit. Animation scales the static load.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity).multilineTextAlignment(.center).padding()
            }
            Divider()
            HStack {
                Text("Structural Study").font(.headline)
                Spacer()
                Button("Close",action:close).keyboardShortcut(.cancelAction)
                Button("Solve") { invalidate(); request += 1; busy = true }.disabled(busy).keyboardShortcut(.defaultAction)
            }.padding(14)
        }
        .onChange(of:load) { invalidate() }
        .onChange(of:choice) { invalidate() }
        .onChange(of:document.part.evaluationID) { invalidate() }
        .task(id:request) { await run() }
    }

    private func export(_ plot:StructuralPlot) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Structural-"+field.rawValue+".png"
        playing = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let view = StructuralChart(plot:plot,field:field,scale:plot.result.defaultScale*scale,
                                      fraction:1,azimuth:yaw,elevation:pitch)
            try view.png().write(to:url,options:.atomic)
        } catch { self.error = error.localizedDescription }
    }
}

extension MacCadMCP {
    static let structuralTool = tool("structural","""
        Estimate one closed solid under static load with linear isotropic 8-node brick elements. Clamp the min or max end of a world axis and distribute forceN [X,Y,Z] over the opposite end. Body ID and revision required. Use 6–28 divisions along longest side, at most 4096 occupied cells. Custom material requires youngMPa, poisson and yieldMPa. Results are full load. Optional detail includes nodes, element indices and peak von Mises stresses. Request image for a PNG with displacement scale (auto if omitted), azimuth and elevation in degrees and optional load fraction 0–1 for animation frames. A screening estimate, sensitive to grid resolution and end constraints.
        """,["revision":integer,"body":string,"axis":choice(["x","y","z"]),"fixed":choice(["min","max"]),
             "forceN":spatialPoint,"divisions":integer,"material":choice(StructuralLoad.Alloy.allCases.map(\.rawValue)),
             "youngMPa":number,"poisson":number,"yieldMPa":number,"image":boolean,"detail":boolean,
             "field":choice(StructuralPlot.Field.allCases.map(\.rawValue)),"scale":number,
             "azimuth":number,"elevation":number,"fraction":number],
        requiring:["revision","body","axis","fixed","forceN"],readOnly:true)

    func structural(_ args:Arguments, in doc:SceneDocument, pngs:inout [Data]) async throws -> Object {
        try requireRevision(args,in:doc)
        let id: CADID = try args.required("body")
        guard let body = doc.part.active[id].flatMap(doc.part.assembledBody) else { throw MCPFailure("Choose an active body.") }
        let axis:String = try args.required("axis"), fixed:String = try args.required("fixed")
        guard let index = ["x","y","z"].firstIndex(of:axis), ["min","max"].contains(fixed) else {
            throw MCPFailure("Choose an axis x, y or z and clamp min or max.")
        }
        var load = StructuralLoad()
        load.axis = index
        load.fixedMax = fixed == "max"
        load.force = try args.required("forceN")
        load.divisions = try args.optional("divisions") ?? 16
        load.alloy = try args.choice("material",as:StructuralLoad.Alloy.self) ?? .aluminum
        if load.alloy == .custom {
            load.young = try args.required("youngMPa")
            load.poisson = try args.required("poisson")
            load.yield = try args.required("yieldMPa")
        } else if ["youngMPa","poisson","yieldMPa"].contains(where:{ args.values[$0] != nil }) {
            throw MCPFailure("Choose custom to provide material properties.")
        }
        let image = try args.optional("image") ?? false
        if !image && ["field","scale","fraction","azimuth","elevation"].contains(where:{ args.values[$0] != nil }) {
            throw MCPFailure("Set image to true when specifying map options.")
        }
        let evaluation = doc.part.evaluationID
        let r = try await load.run(body.scene)
        try Task.checkCancellation()
        try requireRevision(args,in:doc)
        guard doc.part.evaluationID == evaluation else { throw MCPFailure("The model changed during analysis.") }
        var report: Object = [
            "body":id.description,"revision":doc.part.package.manifest.revision,
            "maxStressMPa":r.maxStressMPa,"maxDisplacementMM":r.maxDisplacementMM,"minSafetyFactor":r.minSafetyFactor,
            "volumeMM3":r.volumeMM3,"volumeError":r.volumeError,"reactionN":try json(r.reactionN),"forceN":try json(r.forceN),
            "elements":r.elements.count,"nodes":r.positions.count,"pitchMM":try json(r.pitch),
            "axis":axis,"fixed":fixed,"material":load.alloy.rawValue,"youngMPa":load.material.youngMPa,
            "poisson":load.material.poisson,"yieldMPa":load.material.yieldMPa,
            "scope":"Linear static voxel estimate. Refine the grid and compare geometry, load and boundary assumptions."
        ]
        if try args.optional("detail") ?? false {
            report["positionsMM"] = try json(r.positions)
            report["displacementsMM"] = try json(r.displacements)
            report["cellNodes"] = r.elements
            report["cellStressMPa"] = r.stressMPa
            report["fixedNodes"] = r.fixed
            report["loadedNodes"] = r.loaded
        }
        if image {
            let plot = StructuralPlot(r,name:doc.bodyDisplayNames.label(for:id),axis:index)
            let field = try args.choice("field",as:StructuralPlot.Field.self) ?? .stress
            let scale = try args.optional("scale") ?? r.defaultScale
            let fraction = try args.optional("fraction") ?? 1.0
            let yaw = try args.optional("azimuth") ?? (plot.yaw*180 / .pi)
            let pitch = try args.optional("elevation") ?? 28.0
            guard (0...1).contains(fraction), (0...3e6).contains(scale), abs(yaw)<=360, abs(pitch)<=90 else {
                throw MCPFailure("Use fraction 0–1, scale 0–3000000, azimuth ±360° and elevation ±90°.")
            }
            pngs.append(try StructuralChart(plot:plot,field:field,scale:scale,fraction:fraction,
                                            azimuth:yaw * .pi/180,elevation:pitch * .pi/180).png())
            report["field"] = field.rawValue
            report["scale"] = scale
            report["fraction"] = fraction
        }
        return report
    }
}


/// Keep selection stable while narrowing the list in large assemblies.
struct StudyBodyPicker: View {
    let document: SceneDocument
    @Binding var selection: CADID
    @State private var query = ""

    var body: some View {
        let names = document.bodyDisplayNames
        let bodies = document.part.bodies
        if bodies.count > 20 {
            TextField("Filter bodies", text:$query)
        }
        Picker("Body", selection:$selection) {
            ForEach(bodies.filter {
                $0.id == selection || query.isEmpty || names.label(for:$0.id).localizedCaseInsensitiveContains(query)
            }) { item in
                Text(names.label(for:item.id)).tag(item.id)
            }
        }
    }
}
