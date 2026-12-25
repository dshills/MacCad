import SwiftUI
import simd
import MacCadCore
import MacCadSketch

struct SculptEditor: View {
    @ObservedObject var document: SceneDocument
    let item:SculptEditorItem
    @State private var draft:SculptDraft?
    @State private var failure:String?
    var body:some View {
        Group {
            if let draft { SculptWorkbench(document:document, initial:draft) }
            else if let failure { Text(failure).padding() }
            else { ProgressView() }
        }
        .onAppear {
            do {draft=try SculptDraft(featureID:item.featureID,in:document.part)}
            catch {failure=error.localizedDescription}
        }
    }
}

private final class SculptMeshCache {
    private var key: (design: SculptDesign, sourceID: UUID?)?
    private var resolvedResult: Result<SculptDesign.Cage, Error>?
    private var controlsCache: SculptDesign.Cage?

    func evaluate(_ design: SculptDesign, source: DisplayMesh?) -> (resolved: Result<SculptDesign.Cage, Error>, controls: SculptDesign.Cage?) {
        let sourceID = source?.id
        if let key, let resolvedResult, key.design == design, key.sourceID == sourceID {
            return (resolvedResult, controlsCache)
        }
        let resolved = Result { try design.resolved(source: source) }
        let controls = try? design.editableControls()
        key = (design, sourceID)
        resolvedResult = resolved
        controlsCache = controls
        return (resolved, controls)
    }
}

private struct SculptWorkbench: View {
    enum Finish: String, CaseIterable { case shade = "Form", zebra = "Zebra", bend = "Bend" }
    @State private var finish = Finish.shade
    @State private var normalMove = false
    @State private var targets = Set<CADID>()
    @State private var stock = 3.0
    @State private var gap = 0.75
    @ObservedObject var document:SceneDocument
    @State private var draft:SculptDraft
    let revision:UInt64
    @State private var busy=false
    @State private var message=""
    @State private var selection=0
    @State private var element=Element.vertex
    @State private var axis=SculptDesign.Axis.z
    @State private var mirror=SculptDesign.Axis.x
    @State private var symmetric=false
    @State private var proportional=0.0
    @State private var amount=5.0
    @State private var modifierKind=SculptDesign.Operation.Kind.twist
    @State private var snapshots=[SculptDraft.CageEdit]()
    @State private var rotation=32.0
    @State private var tilt=25.0

    enum Element:String,CaseIterable {case vertex,edge,face}
    init(document:SceneDocument,initial:SculptDraft) {
        self.document=document
        _draft=State(initialValue:initial)
        revision=document.part.package.manifest.revision
    }
    @State private var dragStart:SculptDraft?
    @State private var dragScale:Double=1
    @State private var showHandles=true
    @State private var validatedMesh:SculptDesign.Cage?
    @State private var previewTask:Task<Void,Never>?
    @State private var meshCache = SculptMeshCache()
    private var sourceMesh:DisplayMesh? {draft.source.flatMap{document.part.versions[$0]?.scene.mesh}}
    private var cage:SculptDesign.Cage? {meshCache.evaluate(draft.design, source: sourceMesh).controls}
    private var selected:[[Int]] {
        guard let cage else {return []}
        switch element {
        case .vertex:return cage.vertices.indices.map {[$0]}
        case .edge:return cage.edgePairs
        case .face:return cage.faces
        }
    }

    var body:some View {
        VStack(spacing:0) {
            HStack {
                Image(systemName:"cube.transparent").foregroundStyle(.tint)
                Text("Sculpt").font(.title2.bold())
                Text(draft.editing ? "Edit feature" : "New solid").foregroundStyle(.secondary)
                Spacer()
                Button("Undo cage edit") {
                    if let previous=snapshots.popLast() { draft=previous.undo(in:draft); selection=0 }
                }.disabled(busy || snapshots.isEmpty)
            }.padding(15)
            Divider()
            HStack(spacing:0) {
                VStack(spacing:10) {
                    stage
                    CasePicker("Inspection", selection:$finish) { $0.rawValue }
                        .pickerStyle(.segmented).padding(.horizontal,14)
                    HStack {
                        Label("Orbit",systemImage:"rotate.3d")
                        Slider(value:$rotation,in:-180...180)
                        Text("Tilt")
                        Slider(value:$tilt,in:-88...88)
                    }.padding([.horizontal,.bottom],14)
                }
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        settings
                        if let cage {
                            Divider()
                            edit(cage)
                        }
                        Divider()
                        modifiers
                    }.padding(16)
                }.frame(width:323)
            }.disabled(busy)
            Divider()
            EditorStatusFooter(busy: busy, status: message, previewTitle: "Check solid",
                               onCancel: { previewTask?.cancel(); document.sculptEditor = nil },
                               onPreview: { submit(true) }, onConfirm: { submit(false) })
                .padding(14)
        }
        .frame(minWidth:800,idealWidth:975,maxWidth:1220,minHeight:480,idealHeight:635,maxHeight:900)
        .onChange(of:draft){_,_ in validatedMesh=nil;message=""}
        .onDisappear {previewTask?.cancel()}
    }

    private func submit(_ preview:Bool) {
        busy=true;message="Building solid…"
        previewTask=Task { @MainActor in
            defer {busy=false}
            let submitted=draft
            do {
                let body=try await submitted.run(in:document,revision:revision,preview:preview)
                if preview {
                    guard draft == submitted else {return}
                    let mesh=body.scene.mesh
                    if mesh.indices.count<300_000 {
                        validatedMesh = .init(vertices:mesh.vertices.map{$0.position+mesh.origin},
                            faces:stride(from:0,to:mesh.indices.count,by:3).map {i in (0..<3).map{Int(mesh.indices[i+$0])}})
                    }
                    message="Solid · "+body.scene.properties.volume.formatted(.number.precision(.fractionLength(2)))+" mm³"
                } else {document.sculptEditor=nil}
            } catch {message=error.localizedDescription}
        }
    }

    @ViewBuilder private var settings:some View {
        Text("Starting shape").font(.headline)
        if !draft.editing && !document.part.bodies.isEmpty {
            DisclosureGroup("Fit a cover") {
                VStack(alignment:.leading, spacing:8) {
                    Text("Build around the current bounds. Opens underneath (−Z). Refitting replaces the draft.").font(.caption)
                    ScrollView {
                        LazyVStack(alignment:.leading) {
                            ForEach(document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }) { body in
                                Toggle(body.name, isOn:Binding(get:{targets.contains(body.id)},set:{on in
                                    if on {targets.insert(body.id)} else {targets.remove(body.id)}
                                }))
                            }
                        }
                    }.frame(maxHeight:112)
                    HStack {
                        NumField("Gap · mm",value:$gap,decimals:3)
                        NumField("Stock · mm",value:$stock,decimals:3)
                    }
                    Button("Fit to \(targets.count) bodies") {
                        do {
                            var next = draft
                            try next.fit(Array(targets), in:document.part, gap:gap, stock:stock)
                            snapshots.append(.init(before:draft, after:next)); draft=next; selection=0
                        } catch { message=error.localizedDescription }
                    }.disabled(targets.isEmpty)
                }
            }
        }
        if let pocket = draft.design.pocket {
            let extent = pocket.high - pocket.low
            Text("Fixed pocket · " + [extent.x,extent.y,extent.z].map { $0.formatted(.number.precision(.fractionLength(2))) }.joined(separator:" × ") + " mm")
                .font(.caption).foregroundStyle(.secondary)
            Button("Remove pocket") {
                var next = draft; next.design.pocket = nil
                snapshots.append(.init(before:draft, after:next)); draft = next
            }
        }
        Picker("Cage",selection:Binding(get:{draft.design.seed},set:{kind in
            draft.design=SculptDesign(seed:kind)
            selection=0; snapshots=[]
            draft.source=kind == .body ? document.part.bodies.first?.version : nil
            if kind == .plane {draft.design.size=[100,60,4]}
            if kind == .sphere {draft.design.size=[60,60,60]}
            if kind == .cylinder {draft.design.size=[60,60,80]}
            if kind == .body {draft.design.operations=[.init(kind:.twist,amount:20)]}
        })) {
            ForEach(SculptDesign.Seed.allCases.filter {kind in
                if kind == .custom {return draft.design.seed == .custom}
                if kind == .body {return draft.source != nil || (!draft.editing && !document.part.bodies.isEmpty)}
                return draft.source == nil || !draft.editing
            },id:\.self) {seed in Text(seed == .body ? "Existing body" : seed.rawValue.capitalized).tag(seed)}
        }.disabled(draft.editing && draft.source != nil)
        if draft.design.seed == .body {
            if !draft.editing {
                Picker("Source",selection:$draft.source) {
                    ForEach(document.part.bodies) { b in
                        let name=document.part.package.manifest.bodies.first(where:{$0.id==b.id})?.name
                        Text(name ?? String(b.id.description.prefix(8))).tag(Optional(b.version))
                    }
                }
            }
            Text("Creates a linked, faceted copy. Hide the original to compare. Up to 4,096 triangles.").font(.caption).foregroundStyle(.secondary)
        } else {
            if draft.design.seed != .custom {
                vector("Size · mm", value: .optional($draft.design.size, default: [100, 60, 30]))
                vector("Center · mm", value: .optional($draft.design.center, default: .zero))
            }
            let sharp = Binding.optional($draft.design.sharpness, default: 0)
            HStack { Text("Sharpness"); Slider(value: sharp, in: 0...1); Text(sharp.wrappedValue, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
        }
        let levels = Binding.optional($draft.design.divisions, default: draft.design.seed == .body ? 1 : 2)
        Stepper("Subdivisions   \(levels.wrappedValue)", value: levels, in: 0...3)
    }

    private func vector(_ title: String, value: Binding<SIMD3<Double>>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(SculptDesign.Axis.allCases, id: \.self) { ax in
                    NumField(ax.rawValue.uppercased(), value: .map(value, get: { $0[ax.index] }, set: { $0[ax.index] = $1 }), decimals: 4)
                }
            }
        }
    }

    private func mutate(subdividing: Bool = false, _ operation: (SculptDesign.Cage) throws -> SculptDesign.Cage) {
        do {
            var next = draft
            next.use(try operation(draft.design.editableControls()))
            if subdividing { next.design.divisions = max(0, (next.design.divisions ?? 2) - 1) }
            snapshots.append(.init(before: draft, after: next)); draft = next
        } catch { message = error.localizedDescription }
    }

    private func move(_ distance: Double, from base: SculptDraft) throws {
        let elements = selected
        guard elements.indices.contains(selection) else { return }
        var displacement = SIMD3<Double>.zero; displacement[axis.index] = distance
        let cage = try base.design.editableControls()
        if normalMove { displacement = try cage.direction(of:elements[selection]) * distance }
        draft.use(try cage.moving(elements[selection], by: displacement, radius: proportional, mirror: symmetric ? mirror : nil))
    }

    @ViewBuilder private func edit(_ cage: SculptDesign.Cage) -> some View {
        Toggle("Control cage", isOn: $showHandles)
        CasePicker("Select", selection: $element) { $0.rawValue.capitalized }
            .pickerStyle(.segmented).labelsHidden().onChange(of: element) { _, _ in selection = 0 }
        let count = selected.count
        Stepper("Selected   \(selection + 1) / \(count)", value: $selection, in: 0...max(0, count - 1))
        Toggle("Push or pull along normal",isOn:$normalMove)
        if !normalMove { CasePicker("Move", selection: $axis) { $0.rawValue.uppercased() }.pickerStyle(.segmented) }
        HStack {
            TextField("mm", value: $amount, format: .number)
            Button("Move") {
                let base = draft
                do { try move(amount, from: base); snapshots.append(.init(before: base, after: draft)) } catch { message = error.localizedDescription }
            }
        }
        HStack {
            Toggle("Mirror", isOn: $symmetric)
            CasePicker("Axis", selection: $mirror) { $0.rawValue.uppercased() }.labelsHidden().disabled(!symmetric)
        }
        TextField("Falloff · mm", value: $proportional, format: .number)
        if element == .edge, selected.indices.contains(selection) {
            let edge = selected[selection], active = cage.creases?.contains(where: { Set($0) == Set(edge) }) == true
            HStack {
                Button("Insert loop") { mutate { try $0.loop(edge[0], edge[1]) }; selection = 0 }
                Button(active ? "Soften" : "Crease") {
                    mutate { c in
                        var next = c, hard = c.creases ?? []
                        if active { hard.removeAll { Set($0) == Set(edge) } } else { hard.append(edge) }
                        next.creases = hard; return next
                    }
                }
            }
        }
        Button("Subdivide cage") {
            mutate(subdividing: true) { try $0.refined(sharpness: draft.design.sharpness ?? 0) }
            selection = 0
        }
    }

    @ViewBuilder private var modifiers: some View {
        Text("Deformations").font(.headline)
        HStack {
            CasePicker("Type", selection: $modifierKind) { $0.rawValue.capitalized }.labelsHidden()
            Button("Add") {
                var op = SculptDesign.Operation(kind: modifierKind)
                switch modifierKind {
                case .bend, .twist: op.amount = 30
                case .taper, .stretch, .bulge: op.amount = 0.2
                case .lattice: op.offsets = Array(repeating: .zero, count: 27)
                case .path: op.path = [[-50, 0, 0], [0, 5, 0], [50, 20, 0]]
                }
                draft.design.operations = (draft.design.operations ?? []) + [op]
            }.disabled((draft.design.operations?.count ?? 0) >= 12)
        }
        ForEach(Array((draft.design.operations ?? []).indices), id: \.self) { i in
            let fallback = draft.design.operations![i]
            modifier(.map($draft.design.operations, get: { $0?.indices.contains(i) == true ? $0![i] : fallback },
                          set: { if $0?.indices.contains(i) == true { $0?[i] = $1 } }), i: i)
        }
    }

    @ViewBuilder private func modifier(_ op: Binding<SculptDesign.Operation>, i: Int) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(op.wrappedValue.kind.rawValue.capitalized).bold()
                    Spacer()
                    Button { draft.design.operations?.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                }
                CasePicker("Axis", selection: op.axis) { $0.rawValue.uppercased() }.pickerStyle(.segmented)
                switch op.wrappedValue.kind {
                case .lattice, .path:
                    let path = op.wrappedValue.kind == .path
                    let field = path ? op.path : op.offsets
                    DisclosureGroup(path ? "Path stations" : "Lattice · X fastest") {
                        ForEach(Array((field.wrappedValue ?? []).indices), id: \.self) { j in
                            vector("\(j + 1) · mm", value: .map(field, get: { $0?.indices.contains(j) == true ? $0![j] : .zero },
                                                                set: { if $0?.indices.contains(j) == true { $0?[j] = $1 } }))
                        }
                        if path {
                            HStack {
                                Button("Add station") { field.wrappedValue?.append((field.wrappedValue?.last ?? .zero) + [20, 0, 0]) }
                                Button("Remove last") { _ = field.wrappedValue?.popLast() }.disabled((field.wrappedValue?.count ?? 0) <= 2)
                            }
                        }
                    }
                default:
                    let angle = op.wrappedValue.kind == .bend || op.wrappedValue.kind == .twist
                    TextField(angle ? "Angle · °" : "Gain · 0.1 = 10%", value: op.amount, format: .number)
                    Slider(value: op.amount, in: angle ? -180...180 : -0.9...2)
                }
                HStack {
                    TextField("From", value: .optional(op.start, default: 0), format: .number)
                    TextField("To", value: .optional(op.end, default: 1), format: .number)
                }
                Text("Protect stations outside this 0–1 range.").foregroundStyle(.secondary).font(.caption)
            }.padding(4)
        }
    }

    private var stage:some View {
        let cached = meshCache.evaluate(draft.design, source: sourceMesh)
        let mesh = cached.resolved
        let checked = finish == .shade && validatedMesh != nil
        let resolved = checked ? validatedMesh : try? mesh.get()
        let bends = finish == .bend ? resolved?.bending() ?? [] : []
        let controls = showHandles ? cached.controls : nil
        let groups = controls == nil ? [] : selected
        return GeometryReader { geometry in
            let view = SculptProjection(mesh:resolved,controls:controls,groups:groups,
                                        rotation:rotation,tilt:tilt,size:geometry.size)
            ZStack {
                LinearGradient(colors:[Color(red:0.12,green:0.19,blue:0.25),Color(red:0.035,green:0.055,blue:0.085)],
                               startPoint:.topLeading,endPoint:.bottomTrailing)
                Canvas { context,_ in view.draw(&context,selection:selection,solid:checked,finish:finish,bends:bends,pocket:checked ? nil : draft.design.pocket) }
                    .gesture(DragGesture(minimumDistance:0).onChanged { gesture in
                        if dragStart == nil {
                            guard let hit=view.hit(gesture.startLocation) else {return}
                            selection=hit;dragStart=draft;dragScale=max(0.0001,view.scale)
                        }
                        if let dragStart, abs(gesture.translation.height)>0.75 {
                            do {try move(-gesture.translation.height/dragScale,from:dragStart)}
                            catch {message=error.localizedDescription}
                        }
                    }.onEnded {_ in
                        if let dragStart, draft.design != dragStart.design {snapshots.append(.init(before:dragStart,after:draft))}
                        dragStart=nil
                    })
                VStack(alignment:.leading) {
                    HStack {
                        Text(checked ? "Solid check" : "Cage preview").bold()
                        Spacer()
                        if let resolved {Text("\(resolved.faces.count) faces").monospacedDigit()}
                    }
                    Spacer()
                    if case .failure(let error)=mesh {Text(error.localizedDescription).foregroundStyle(.orange)}
                    else if let peak = bends.max() {
                        Text("Blue → amber · 0–\(peak.formatted(.number.precision(.significantDigits(3)))) rad/mm · sampled")
                    } else if controls != nil {
                        Text(normalMove ? "Drag up to pull, down to push." : "Drag a gold point vertically to move along \(axis.rawValue.uppercased()).")
                    }
                }.padding(15).font(.callout).foregroundStyle(.white.opacity(0.85)).allowsHitTesting(false)
            }
        }
    }
}

private struct SculptProjection {
    typealias P=SIMD3<Double>
    let mesh:SculptDesign.Cage?
    let controls:SculptDesign.Cage?
    let points:[P],cage:[P],markers:[P]
    let groups:[[Int]]
    let scale:Double
    let offset:CGPoint
    let orientation: simd_quatd
    init(mesh:SculptDesign.Cage?,controls:SculptDesign.Cage?,groups:[[Int]],rotation:Double,tilt:Double,size:CGSize) {
        self.mesh=mesh;self.controls=controls;self.groups=groups
        let q=simd_quatd(angle:(tilt-90)*Double.pi/180,axis:[1,0,0])*simd_quatd(angle:rotation*Double.pi/180,axis:[0,0,1])
        orientation=q
        let rendered=(mesh?.vertices ?? []).map(q.act)
        let control=(controls?.vertices ?? []).map(q.act)
        points=rendered;cage=control
        markers=groups.map { group in group.reduce(P.zero){$0+control[$1]}/Double(group.count) }
        let combined=rendered+control
        let low=combined.reduce(combined.first ?? .zero,simd_min)
        let high=combined.reduce(combined.first ?? .zero,simd_max)
        let s=min((size.width-56)/max(1,high.x-low.x),(size.height-100)/max(1,high.y-low.y))
        scale=s
        offset=CGPoint(x:size.width/2-(high.x+low.x)*s/2,y:size.height/2+(high.y+low.y)*s/2)
    }
    func screen(_ p:P)->CGPoint {CGPoint(x:offset.x+scale*p.x,y:offset.y-scale*p.y)}
    func hit(_ p:CGPoint)->Int? {
        let distances=markers.map { v in hypot(screen(v).x-p.x,screen(v).y-p.y) }
        return distances.indices.filter {distances[$0]<18}.min {distances[$0]<distances[$1]}
    }
    func draw(_ ctx:inout GraphicsContext,selection:Int,solid:Bool,finish:SculptWorkbench.Finish,bends:[Double],pocket:SculptDesign.Pocket?) {
        if let mesh {
            let peak = max(1e-8,bends.max() ?? 0)
            let faces=mesh.faces.enumerated().map {i,f in (f.reduce(0.0){$0+points[$1].z}/Double(f.count),f,i)}
            for (_,f,index) in faces.sorted(by:{$0.0<$1.0}) {
                let n=simd_cross(points[f[1]]-points[f[0]],points[f[2]]-points[f[0]])
                let light=simd_dot(n/max(simd_length(n),1e-9),[-0.42,0.64,0.64])
                let k=0.38+0.57*abs(light)
                var path=Path()
                path.move(to:screen(points[f[0]]))
                for i in f.dropFirst() {path.addLine(to:screen(points[i]))}
                path.closeSubpath()
                var color=Color(red:k*0.68,green:k*0.88,blue:k)
                if finish == .zebra {
                    let unit = n/max(1e-12,simd_length(n))
                    let reflection = 2*unit.z*unit - P(0,0,1)
                    color = sin(atan2(reflection.x,reflection.z)*7) > 0 ? .white : Color(red:0.04,green:0.08,blue:0.12)
                } else if bends.indices.contains(index) {
                    let t = sqrt(bends[index]/peak)
                    color = Color(red:0.04+0.96*t,green:0.32+0.4*t,blue:0.88-0.8*t)
                }
                ctx.fill(path,with:.color(color))
                ctx.stroke(path,with:.color(solid || finish != .shade ? color : .black.opacity(0.28)),lineWidth:solid ? 0.8 : 0.55)
            }
        }
        if let pocket {
            var path = Path()
            for i in 0..<8 {
                var p = pocket.low
                for d in 0..<3 where i & (1<<d) != 0 { p[d] = pocket.high[d] }
                for d in 0..<3 where i & (1<<d) == 0 {
                    var end = p; end[d] = pocket.high[d]
                    path.move(to:screen(orientation.act(p)))
                    path.addLine(to:screen(orientation.act(end)))
                }
            }
            ctx.stroke(path,with:.color(.mint),style:StrokeStyle(lineWidth:1.3,dash:[5,3]))
        }
        guard let controls else {return}
        let active=groups.indices.contains(selection) ? groups[selection] : []
        let gold=Color(red:1,green:0.73,blue:0.29)
        for e in controls.edgePairs {
            var path=Path()
            path.move(to:screen(cage[e[0]]));path.addLine(to:screen(cage[e[1]]))
            let selected=e.allSatisfy(active.contains)
            let crease=controls.creases?.contains(where:{Set($0)==Set(e)})==true
            ctx.stroke(path,with:.color(selected ? gold : crease ? .pink : .white.opacity(0.53)),lineWidth:selected || crease ? 2:1)
        }
        for (i,m) in markers.enumerated() {
            let v=screen(m), r=CGFloat(selection==i ? 6 : 4)
            let path=Path(ellipseIn:CGRect(x:v.x-r,y:v.y-r,width:2*r,height:2*r))
            ctx.fill(path,with:.color(gold))
            ctx.stroke(path,with:.color(selection==i ? .white : .black.opacity(0.7)),lineWidth:1.4)
        }
    }
}
