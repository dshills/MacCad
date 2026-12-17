import MacCadCore
import MacCadSketch
import SwiftUI
import simd

private extension SpatialFeature {
    func isCompatible(with replacement: Self) -> Bool {
        switch (self, replacement) {
        case (.path, .path), (.loft, .loft): true
        default: false
        }
    }
}

struct SpatialEdit: Identifiable {
    let id: CADID
    var value: SpatialFeature
    var sources: [CADID]
    var editing: Bool
    var name: String?

    init(_ value: SpatialFeature, sources: [CADID] = [], editing id: CADID? = nil, name: String? = nil) {
        self.id = id ?? CADID()
        self.value = value
        self.sources = sources
        self.editing = id != nil
        self.name = name
    }

    static func existing(_ f: Feature) -> Self? {
        guard f.enabled, case .spatial(let value) = f.parameters else { return nil }
        if case .surface = value { return nil }
        return Self(value, sources: f.inputs.compactMap(\.producer), editing: f.id)
    }

    @MainActor func apply(_ document: SceneDocument, revision: UInt64, preview: Bool) async throws -> PartEvaluation {
        guard document.canStartFeature, !document.isExporting else { throw MCPFailure("Finish the active edit first.") }
        var package = document.part.package
        let inputs = sources.map(FeatureInput.featureSource)
        if editing {
            guard let index = package.manifest.features.firstIndex(where: { $0.id == id }),
                  let old = Self.existing(package.manifest.features[index]), old.value.isCompatible(with: value),
                  package.manifest.features[index].enabled else { throw MCPFailure("Select an enabled \(value.title) to edit.") }
            package.manifest.features[index].parameters = .spatial(value)
            package.manifest.features[index].inputs = inputs
            if let name { package.manifest.features[index].name = name }
        } else {
            let owner = sources.first.flatMap { source in package.manifest.features.first { $0.id == source }?.componentID }
            package.manifest.features.append(Feature(.spatial(value), inputs: inputs, name: name, id: id,
                componentID: sources.isEmpty ? document.activeComponentID : owner))
        }
        return try await document.evaluateMCPModel(at: revision, selection: id, preview: preview) { history in
            let candidate = try await history.prepare(package, editing: id)
            guard candidate.result.states[id] == .valid else { throw MCPFailure("Could not rebuild \(value.title).") }
            return candidate
        }
    }
}

extension MacCadMCP {
    static let spatialPoint: Object = ["type":"array", "items":number, "minItems":3, "maxItems":3]
    static let sketch3DTool = tool("sketch_3d", "Create or replace a 3D path in component mm. Each station has point [x,y,z], optional incoming chord length, relation to the previous station or segment, and optional Hermite tangent vector. Closed loops omit the duplicate endpoint. Use featureID to edit. Returns solved XYZ and sampled length.",
        ["revision":integer,"name":string,"featureID":string,"preview":boolean,"smooth":boolean,"closed":boolean,
         "stations":["type":"array","minItems":2,"maxItems":64,"items":modelingObject(["point":spatialPoint,
            "length":number,"relation":choice(SpatialSketch.Relation.allCases.map(\.rawValue)), "tangent":spatialPoint],requiring:["point"])] as Object],
        requiring:["revision","stations"])

    func sketch3D(_ args: Arguments, in document: SceneDocument) async throws -> Object {
        let sketch = try SpatialSketch(args.required("stations"), smooth: args.optional("smooth") ?? true,
                                       closed: args.optional("closed") ?? false)
        let edit = try SpatialEdit(.path(sketch), editing: args.optional("featureID"), name: args.optional("name"))
        let preview = try args.optional("preview") ?? false
        let stations = try sketch.solved(), samples = try sketch.samples(subdivisions: 40)
        let length = zip(samples,samples.dropFirst()).reduce(0.0) { $0 + simd_distance($1.0,$1.1) }
        _ = try await edit.apply(document, revision: args.required("revision"), preview: preview)
        return ["revision":document.part.package.manifest.revision, "featureID":edit.id.description,
                "preview":preview,"stationsMM":stations.map { [$0.x,$0.y,$0.z] }, "sampledLengthMM":length]
    }
}

extension SceneDocument {
    func startSpatialSketch() {
        spatialEditor = SpatialEdit(.path(SpatialSketch([.init([0,0,0]),.init([24,0,0]),.init([50,16,32]),.init([74,44,32])])))
    }
}

struct SpatialEditor: View {
    @ObservedObject var document: SceneDocument
    let edit: SpatialEdit
    @State private var draft: SpatialSketch
    @State private var index = 0
    @State private var revision: UInt64
    @State private var error = ""
    @State private var working = false
    @Environment(\.dismiss) var dismiss

    init(document: SceneDocument, edit: SpatialEdit) {
        self.document = document; self.edit = edit
        _revision = State(initialValue: document.part.package.manifest.revision)
        if case .path(let p) = edit.value { _draft = State(initialValue:p) }
        else { _draft = State(initialValue:SpatialSketch([])) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Label("3D Sketch", systemImage:"point.3.connected.trianglepath.dotted").font(.title2.bold())
            HStack(alignment:.top,spacing:18) {
                SpatialCanvas(sketch:$draft,index:$index).frame(minWidth:425,minHeight:360)
                inspector.frame(width:260)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Toggle("Smooth", isOn:Binding(get:{draft.smooth},set:{ new in
                    draft.smooth = new
                    if !new { for i in draft.stations.indices { draft.stations[i].tangent = nil } }
                }))
                Toggle("Close loop",isOn:$draft.closed)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply",action:apply).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:800,height:560).disabled(working)
    }
    private var inspector: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker("Station",selection:$index) {
                    ForEach(draft.stations.indices,id:\.self) { i in Text("\(i+1) of \(draft.stations.count)").tag(i) }
                }
                Button { let p = draft.stations[index].point
                    draft.stations.insert(.init(p+[10,10,0]), at:index+1); index += 1
                } label:{ Image(systemName:"plus") }.disabled(draft.stations.count>=64)
                Button { let i=index; index=max(0,i-1); draft.stations.remove(at:i)
                    draft.stations[0].relation=nil;draft.stations[0].length=nil
                } label:{ Image(systemName:"minus") }.disabled(draft.stations.count<=2)
            }
            Text("Position · mm").font(.headline)
            vector(Binding(get:{draft.stations[index].point}, set:{draft.stations[index].point=$0}))
            if index>0 {
                Picker("Incoming", selection:Binding(get:{draft.stations[index].relation ?? .free},
                    set:{draft.stations[index].relation=$0})) {
                    ForEach(SpatialSketch.Relation.allCases,id:\.self) { r in Text(r.rawValue.uppercased()).tag(r) }
                }
                HStack {
                    Toggle("Length",isOn:Binding(get:{draft.stations[index].length != nil},set:{ on in
                        let p = (try? draft.solved()) ?? draft.stations.map(\.point)
                        guard index > 0 else { return }
                        draft.stations[index].length = on ? simd_distance(p[index], p[index-1]) : nil
                    }))
                    if draft.stations[index].length != nil {
                        TextField("mm",value:Binding(get:{draft.stations[index].length ?? 0},set:{draft.stations[index].length=$0}),format:.number)
                    }
                }
            }
            if draft.smooth {
                Toggle("Set tangent",isOn:Binding(get:{draft.stations[index].tangent != nil},set:{draft.stations[index].tangent = $0 ? [15,0,0] : nil}))
                if draft.stations[index].tangent != nil {
                    vector(Binding(get:{draft.stations[index].tangent ?? .zero},set:{draft.stations[index].tangent=$0}))
                }
            }
            if let p = try? draft.solved()[index] {
                Text(String(format:"Solved   %.2f   %.2f   %.2f",p.x,p.y,p.z)).font(.caption.monospacedDigit())
            } else { Text("Check the segment constraints.").foregroundStyle(.orange) }
        }.textFieldStyle(.roundedBorder)
    }
    private func vector(_ point: Binding<SIMD3<Double>>) -> some View {
        HStack {
            ForEach(0..<3,id:\.self) { i in
                VStack(alignment:.leading) {
                    Text(["X","Y","Z"][i]).foregroundStyle(.secondary).font(.caption)
                    TextField("mm",value:Binding(get:{point.wrappedValue[i]},set:{point.wrappedValue[i]=$0}),format:.number)
                }
            }
        }
    }
    private func apply() {
        working = true
        var candidate=edit; candidate.value = .path(draft)
        Task { @MainActor in
            defer { working = false }
            do { _ = try await candidate.apply(document,revision:revision,preview:false);dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct SpatialCanvas: View {
    @Binding var sketch: SpatialSketch
    @Binding var index: Int
    @State private var yaw = 0.57
    @State private var pitch = 0.49
    @State private var orbit: SIMD2<Double>?
    @State private var drag: (point:SIMD3<Double>, scale:Double, center:SIMD3<Double>)?
    @State private var plane = 0
    private typealias P = SIMD3<Double>
    var body: some View {
        let points = (try? sketch.solved()) ?? sketch.stations.map(\.point)
        let path = (try? sketch.samples(subdivisions:32)) ?? points
        let center = drag?.center ?? path.reduce(P.zero,+)/Double(path.count)
        let radius = max(10,path.map { simd_distance($0,center) }.max() ?? 0)
        let u = P(cos(yaw),sin(yaw),0)
        let v = P(-sin(yaw)*sin(pitch),cos(yaw)*sin(pitch),cos(pitch))
        return GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let scale = drag?.scale ?? min(w,h)*0.4/radius
            let xy: (P) -> CGPoint = { p in
                CGPoint(x:w/2+simd_dot(p-center,u)*scale, y:h/2-simd_dot(p-center,v)*scale)
            }
            ZStack {
                LinearGradient(colors:[Color(red:0.065,green:0.092,blue:0.14),Color(red:0.12,green:0.18,blue:0.23)],startPoint:.top,endPoint:.bottomTrailing)
                Canvas { ctx,_ in
                    func line(_ pts:[P],_ color:Color,_ width:CGFloat) {
                        var curve=Path()
                        curve.addLines(pts.map(xy))
                        ctx.stroke(curve,with:.color(color),lineWidth:width)
                    }
                    let x=P(1,0,0),y=P(0,1,0),z=P(0,0,1)
                    let a=plane==2 ? y:x, b=plane==0 ? y:z
                    for i in -8...8 {
                        let delta=Double(i)/8*radius, o=points[index]
                        line([o+delta*a-radius*b,o+delta*a+radius*b],.white.opacity(0.1),1)
                        line([o+delta*b-radius*a,o+delta*b+radius*a],.white.opacity(0.1),1)
                    }
                    line(points,.white.opacity(0.3),1)
                    line(path,.cyan,2.5)
                    for (i,p) in points.enumerated() {
                        let q=xy(p)
                        let circle=Path(ellipseIn:CGRect(x:q.x-5,y:q.y-5,width:10,height:10))
                        ctx.fill(circle,with:.color(i==index ? .orange:.white))
                        ctx.draw(Text(String(i+1)).font(.caption.bold()).foregroundColor(.white),at:CGPoint(x:q.x,y:q.y-16))
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { event in
                    let dx=event.translation.width,dy=event.translation.height
                    if drag==nil && orbit==nil {
                        let dist: (Int)->Double = { i in let q=xy(points[i]);return hypot(q.x-event.startLocation.x,q.y-event.startLocation.y) }
                        if let i=points.indices.min(by:{dist($0)<dist($1)}), dist(i)<14 {
                            index=i;drag=(points[i],scale,center)
                        } else { orbit=[yaw,pitch] }
                    }
                    if let orbit {
                        yaw=orbit.x+dx*0.009;pitch=min(1.52,max(-1.52,orbit.y+dy*0.009))
                    } else if let drag, abs(dx)+abs(dy)>1 {
                        let a=plane==2 ? 1:0,b=plane==0 ? 1:2
                        let det=u[a]*v[b]-v[a]*u[b]
                        guard abs(det)>0.03 else { return }
                        var point=drag.point
                        point[a]+=(dx*v[b]+dy*u[b])/(det*drag.scale)
                        point[b]+=(-dy*u[a]-dx*v[a])/(det*drag.scale)
                        sketch.stations[index].point=point
                    }
                }.onEnded { _ in drag=nil;orbit=nil })
                VStack {
                    Picker("Drag plane",selection:$plane) {
                        Text("XY").tag(0);Text("XZ").tag(1);Text("YZ").tag(2)
                    }.pickerStyle(.segmented).frame(width:235)
                    Spacer()
                    Text("Drag a point on the plane or drag the background to orbit.").font(.caption)
                }.padding(12).environment(\.colorScheme,.dark).foregroundStyle(.white)
            }.clipShape(RoundedRectangle(cornerRadius:12))
        }
    }
}

extension MacCadMCP {
    static let spatialLoftTool = tool("spatial_loft", """
    Sweep along one open 3D sketch, or loft through 2–12 closed linear 3D sketch sections in matching corner order. Supply sketch feature IDs as sources, then append up to two smooth rails and specify railCount. Each guide station matches the same corner of successive sections. Circle width is diameter. Rectangle width follows the projected up vector. Polygon uses planar [x,y] vertices in mm. endScale and noncircular twistDegrees vary along the transported frame. Hollow wall is for round profiles. Edit via featureID. Preview leaves history unchanged.
    """, ["revision":integer,"name":string,"featureID":string,"preview":boolean,
          "profile":choice(SpatialLoft.Profile.allCases.map(\.rawValue)),
          "sources":["type":"array","minItems":1,"maxItems":14,"items":string] as Object,
          "width":number,"height":number,"wall":number,"twistDegrees":number,"endScale":number,"up":spatialPoint,
          "polygon":["type":"array","items":["type":"array","items":number,"minItems":2,"maxItems":2] as Object] as Object,
          "ruled":boolean,"railCount":integer],requiring:["revision","sources","profile"])

    func spatialLoft(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let p = try SpatialLoft(profile:args.required("profile"),width:args.optional("width") ?? 8,
                                height:args.optional("height") ?? 4,endScale:args.optional("endScale") ?? 1,
                                twist:args.optional("twistDegrees") ?? 0,up:args.optional("up"),polygon:args.optional("polygon"),
                                wall:args.optional("wall") ?? 0,ruled:args.optional("ruled") ?? false,railCount:args.optional("railCount") ?? 0)
        let edit = try SpatialEdit(.loft(p),sources:args.required("sources"),editing:args.optional("featureID"),name:args.optional("name"))
        let preview = try args.optional("preview") ?? false
        let result = try await edit.apply(doc, revision:args.required("revision"),preview:preview)
        guard let body = result.versions.first(where:{$0.key.featureId == edit.id})?.value else { throw MCPFailure("No solid was generated.") }
        return ["featureID":edit.id.description,"bodyID":body.id.description,"volumeMM3":body.scene.properties.volume,
                "revision":doc.part.package.manifest.revision,"preview":preview]
    }
}

extension SceneDocument {
    func beginSpatialLoft() {
        let first = part.package.manifest.features.first { if case .spatial(.path) = $0.parameters { return $0.enabled }; return false }
        let chosen = selectedRecord.flatMap { f -> Feature? in if case .spatial(.path) = f.parameters { return f };return nil }
        let sources = (chosen ?? first).map { [$0.id] } ?? []
        spatialEditor = SpatialEdit(.loft(SpatialLoft()),sources:sources)
    }
}

struct SpatialLoftEditor: View {
    @ObservedObject var document: SceneDocument
    let edit: SpatialEdit
    @State private var p: SpatialLoft
    @State private var ids: [CADID]
    @State private var revision: UInt64
    @State private var report = ""
    @State private var busy = false
    @State private var preview: DisplayMesh?
    @Environment(\.dismiss) private var dismiss

    init(document:SceneDocument, edit:SpatialEdit, loft:SpatialLoft) {
        self.document=document; self.edit=edit
        _ids = State(initialValue:edit.sources); _p = State(initialValue:loft)
        _revision=State(initialValue:document.part.package.manifest.revision)
    }
    private var options: [Feature] {
        document.part.package.manifest.features.prefix(while:{$0.id != edit.id}).filter {
            if case .spatial(.path) = $0.parameters { return $0.enabled }
            return false
        }
    }

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            Label("Spatial Sweep & Loft",systemImage:"square.3.layers.3d").font(.title2.bold())
            HStack(spacing:18) {
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        if options.isEmpty { Text("First draw a path with Model → 3D Sketch.") }
                        Picker("Profile",selection:$p.profile) {
                            ForEach(SpatialLoft.Profile.allCases,id:\.self) { item in
                                Text(item == .sections ? "Loft sections" : item.rawValue.capitalized).tag(item)
                            }
                        }.onChange(of:p.profile) { _, profile in
                            p = SpatialLoft(profile:profile)
                            if profile != .sections { ids = Array(ids.prefix(1)) }
                            if profile == .polygon { p.polygon = [[-5,-3],[5,-3],[0,4]] }
                        }
                        ForEach(ids.indices,id:\.self) { i in
                            HStack {
                                Picker(p.profile != .sections ? "Path" : i < ids.count-p.railCount ? "Section \(i+1)" : "Rail",selection:Binding(
                                    get:{ ids.indices.contains(i) ? ids[i] : edit.id },
                                    set:{ if ids.indices.contains(i) { ids[i] = $0 } }
                                )) {
                                    ForEach(options,id:\.id) { f in
                                        Text("\(f.name)  ·  \(f.id.description.prefix(6))").tag(f.id)
                                    }
                                }
                                if p.profile == .sections && ids.count>1 { Button("−") { if ids.indices.contains(i) { ids.remove(at:i) } } }
                            }
                        }
                        if p.profile == .sections {
                            Button("Add section or rail") { if let f=options.first(where:{ !ids.contains($0.id) }) { ids.append(f.id) } }
                                .disabled(ids.count>=min(options.count,14))
                            Stepper("Trailing rails   \(p.railCount)",value:$p.railCount,in:0...2)
                                .onChange(of:p.railCount) { _, count in if count > 0 { p.ruled = false } }
                            Text("Choose closed, straight-sided loops. Add smooth guide paths last.").font(.caption)
                        } else {
                            sweepFields
                        }
                        Toggle("Ruled between stations",isOn:$p.ruled).disabled(p.railCount>0)
                    }
                }.frame(width:310)
                Group {
                    if let preview { ReferencePlot(lines: InspectionLine.outline(preview)) }
                    else { ContentUnavailableView("Preview",systemImage:"cube.transparent",description:Text("Check the sections before applying.")) }
                }.frame(width:350,height:340)
            }
            Text(report).font(.callout).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview") { run(true) }
                Button("Apply") { run(false) }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:730,height:505).disabled(busy)
        .onChange(of:p) { preview=nil;report="" }.onChange(of:ids) { preview=nil;report="" }
    }

    @ViewBuilder private var sweepFields: some View {
        if p.profile == .polygon {
            ForEach(0..<(p.polygon?.count ?? 0),id:\.self) { i in
                HStack {
                    ForEach(0..<2,id:\.self) { j in
                        TextField(j == 0 ? "X" : "Y",value:Binding(get:{
                            guard let points = p.polygon, points.indices.contains(i) else { return 0.0 }
                            return points[i][j]
                        },set:{ if p.polygon?.indices.contains(i) == true { p.polygon?[i][j]=$0 } }),format:.number)
                    }
                    Button("−") { if p.polygon?.indices.contains(i) == true { p.polygon?.remove(at:i) } }.disabled((p.polygon?.count ?? 0)<=3)
                }
            }
            Button("Add vertex") { p.polygon?.append([0,0]) }.disabled((p.polygon?.count ?? 0)>=64)
        } else {
            field(p.profile == .circle ? "Diameter" : "Width",$p.width)
            if p.profile == .rectangle { field("Height",$p.height) }
            else { field("Wall (0 for solid)",$p.wall) }
        }
        field("End scale",$p.endScale)
        if p.profile != .circle { field("Twist °",$p.twist) }
        Toggle("Set start axis",isOn:Binding(get:{p.up != nil},set:{p.up = $0 ? [0,0,1]:nil}))
        if p.up != nil {
            HStack {
                ForEach(0..<3,id:\.self) { i in
                    TextField(["X","Y","Z"][i],value:Binding(get:{p.up?[i] ?? 0},set:{p.up?[i]=$0}),format:.number)
                }
            }
        }
    }
    private func field(_ label:String,_ binding:Binding<Double>) -> some View {
        HStack { Text(label);Spacer();TextField("mm",value:binding,format:.number).frame(width:90) }
    }
    private func run(_ checking:Bool) {
        busy=true;report="Building…"
        var item=edit;item.value = .loft(p);item.sources=ids
        Task { @MainActor in
            defer { busy=false }
            do {
                let result=try await item.apply(document,revision:revision,preview:checking)
                if !checking { dismiss();return }
                if let body=result.versions.first(where:{$0.key.featureId==item.id})?.value {
                    preview=body.scene.mesh
                    report=String(format:"Volume   %.2f mm³",body.scene.properties.volume)
                }
            } catch { report=error.localizedDescription }
        }
    }
}
