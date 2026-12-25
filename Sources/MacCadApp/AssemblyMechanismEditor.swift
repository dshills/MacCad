import MacCadCore
import MacCadSketch
import SwiftUI
import simd

extension SceneDocument {
    @discardableResult
    func setMechanism(_ mechanism:AssemblyMechanism?, at revision:UInt64, preview:Bool) async throws -> PartEvaluation {
        var package = part.package
        package.manifest.mechanism = mechanism
        return try await evaluateMCPModel(at:revision,preview:preview) { history in
            try await history.prepare(package)
        }
    }
}

extension MacCadMCP {
    static let mechanismTool: Tool = {
        let quaternion: Object = ["type":"array","items":number,"minItems":4,"maxItems":4]
        let pose = modelingObject(["translation":spatialPoint,"rotation":quaternion], requiring:["translation","rotation"])
        let members: Object = ["type":"array","items":string,"minItems":1]
        let group = modelingObject(["name":string,"bodies":members,"pose":pose],requiring:["name","bodies"])
        let anchor = modelingObject(["body":string,"point":spatialPoint,"axis":spatialPoint],requiring:["point"])
        let kinds = choice(AssemblyMechanism.Kind.allCases.map(\.rawValue))
        let rule = modelingObject(["kind":kinds,"a":anchor,"b":anchor,"value":number],requiring:["kind","a","b"])
        let groups: Object = ["type":"array","items":group,"minItems":1,"maxItems":32]
        let rules: Object = ["type":"array","items":rule,"maxItems":128]
        let graph = modelingObject(["groups":groups,"constraints":rules,"study":linkageSchema],requiring:["groups","constraints"])
        let drag = modelingObject(["body":string,"point":spatialPoint,"to":spatialPoint],requiring:["body","point","to"])
        return tool("assembly_mechanism","""
            Inspect with document and revision. Supply mechanism to replace the rigid groups and their simultaneous
            constraints, including closed loops. Each group has unique body IDs. An anchor names any member body,
            or omits body for ground. Use authored world coordinates in mm. Spherical matches points. Universal
            also keeps axes perpendicular. Hinge aligns axes. Parallel aligns axes only. Fixed matches points and
            locks relative orientation. Slider maintains orientation and slides on A's axis. Distance takes positive
            value in mm. Offset sets signed separation along A's axis. Pose is optional translation and unit XYZW
            quaternion. Pass constraintNumber (one-based) and constraint to replace one rule. Drag.point is the
            authored handle and drag.to the desired world point. Read solution.dragPoint for actual reachable point,
            degreesOfFreedom, per-group mobility and redundant rows. preview:true evaluates without saving. Use clear:true
            alone to restore authored placements.
            """,["revision":integer,"mechanism":graph,"constraintNumber":integer,"constraint":rule,
                 "drag":drag,"clear":boolean,"preview":boolean],requiring:["revision"])
    }()

    func mechanism(_ args:Arguments, in doc:SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let current = doc.part.package.manifest
        let graph: AssemblyMechanism? = try args.optional("mechanism")
        let rule: AssemblyMechanism.Constraint? = try args.optional("constraint")
        let index: Int? = try args.optional("constraintNumber")
        let drag: AssemblyMechanism.Drag? = try args.optional("drag")
        let preview = try args.optional("preview") ?? false
        let clear = try args.optional("clear") ?? false
        let editing = rule != nil || index != nil
        let change = graph != nil || editing || drag != nil
        guard !clear || !change else { throw MCPFailure("Clear the mechanism separately.") }
        var response:Object = ["preview":preview,"revision":current.revision,"configured":false]
        if clear {
            if current.mechanism != nil {
                try await doc.setMechanism(nil,at:current.revision,preview:preview)
                response["revision"] = doc.part.package.manifest.revision
            }
            return response
        }
        guard var graphToSolve = graph ?? current.mechanism else {
            if change { throw MCPFailure("Define a mechanism before moving it.") }
            return response
        }
        if editing {
            guard graph == nil, let rule, let index, index > 0, index <= graphToSolve.constraints.count else {
                throw MCPFailure("Use constraintNumber and constraint on an existing mechanism.")
            }
            graphToSolve.constraints[index-1] = rule
        }
        let solution = try graphToSolve.solve(drag:drag)
        if change {
            try await doc.setMechanism(solution.mechanism,at:current.revision,preview:preview)
            response["revision"] = doc.part.package.manifest.revision
        }
        response["configured"] = true
        response["mechanism"] = try json(solution.mechanism)
        var report:Object = ["rank":solution.rank,"degreesOfFreedom":solution.degreesOfFreedom,
                             "mobility":solution.mobility,"redundant":solution.redundant,
                             "iterations":solution.iterations,"maxResidual":solution.maxResidual]
        if let p = solution.dragPoint { report["dragPoint"] = vector(p) }
        response["solution"] = report
        return response
    }
}

/// Changing the drag plane, row or message redraws the editor without changing the constraints.
private final class MechanismSolve {
    private var last: (model: AssemblyMechanism, result: Result<AssemblyMechanism.Solution, Error>)?

    func callAsFunction(_ model: AssemblyMechanism) -> Result<AssemblyMechanism.Solution, Error> {
        if let last, last.model == model { return last.result }
        let result = Result { try model.solve() }
        last = (model, result)
        return result
    }
}

struct AssemblyMechanismEditor: View {
    typealias Model = AssemblyMechanism
    typealias Point = SIMD3<Double>
    let document: SceneDocument
    let revision: UInt64
    let records: [BodyRecord]
    let centers: [CADID:Point]
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Model
    @State private var solve = MechanismSolve()
    @State private var groupsOpen: Bool
    @State private var group = 0
    @State private var row = 0
    @State private var next: Model.Kind = .spherical
    @State private var working = false
    @State private var message = ""
    @State private var plane = 0

    init(document:SceneDocument) {
        self.document = document
        let part = document.part
        let manifest = part.package.manifest
        revision = manifest.revision
        let model = manifest.mechanism ?? Model(groups:[],constraints:[])
        _draft = State(initialValue:model)
        _groupsOpen = State(initialValue:model.groups.isEmpty)
        let active = manifest.bodies.filter { part.active[$0.id] != nil }
        records = active
        var points = [CADID:Point]()
        for record in active {
            if let v = part.active[record.id], let p = part.componentBody(v)?.scene.properties {
                points[record.id] = (p.minimum+p.maximum)/2
            }
        }
        centers = points
    }

    var body: some View {
        let result = solve(draft)
        let solution = try? result.get()
        VStack(spacing:14) {
            HStack {
                Label("Assembly Mechanism",systemImage:"point.3.connected.trianglepath.dotted").font(.title2.bold())
                Spacer()
                if let solution {
                    let n = solution.degreesOfFreedom
                    Label(n == 0 ? "Fully constrained" : "\(n) degree\(n == 1 ? "" : "s") of freedom",
                          systemImage:n == 0 ? "lock.fill":"move.3d")
                        .foregroundStyle(n == 0 ? Color.mint : Color.primary)
                }
            }
            HStack(alignment:.top,spacing:16) {
                VStack {
                    Picker("Drag plane",selection:$plane) {
                        Text("XY").tag(0);Text("XZ").tag(1);Text("YZ").tag(2)
                    }.pickerStyle(.segmented).frame(width:240)
                    MechanismDiagram(model:$draft,solution:solution,centers:centers,plane:plane,
                                     group:$group,row:$row,issue:$message)
                    if draft.groups.indices.contains(group), let solution {
                        let n = solution.mobility[group]
                        Text("\(draft.groups[group].name)  ·  \(n == 0 ? "Locked" : "\(n) free direction\(n == 1 ? "" : "s")")")
                            .font(.headline)
                    }
                    Text("Drag a numbered body or its anchors. Squares mark ground.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                VStack(alignment:.leading) {
                    Picker("Edit",selection:$groupsOpen) {
                        Text("Rigid groups").tag(true)
                        Text("Constraints").tag(false)
                    }.pickerStyle(.segmented).labelsHidden()
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            if groupsOpen { groupControls } else { constraints(solution) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                }.frame(width:330)
            }
            if !draft.groups.isEmpty, case .failure(let error) = result {
                Text(error.localizedDescription).foregroundStyle(.orange)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            HStack {
                if document.part.package.manifest.mechanism != nil {
                    Button("Clear mechanism",role:.destructive) { apply(nil) }
                        .help("Remove all groups and constraints and return to the authored placements. Undo restores the mechanism.")
                }
                Button("Reset pose") {
                    for i in draft.groups.indices { draft.groups[i].pose = nil }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if let solution { apply(solution.mechanism) }
                }.disabled(solution == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:860,height:600).disabled(working)
            .onChange(of:draft) { _,_ in message = "" }
    }

    func apply(_ value:Model?) {
        working = true
        Task { @MainActor in
            defer { working = false }
            do { try await document.setMechanism(value,at:revision,preview:false); dismiss() }
            catch { message = error.localizedDescription }
        }
    }

    @ViewBuilder private var groupControls: some View {
        let occupied = draft.members
        let available = records.filter { !occupied.contains($0.id) }
        Text("Bodies in a group move as one link. Leave the frame out of the groups to use it as ground.")
            .font(.callout).foregroundStyle(.secondary)
        Menu("New group from body…") {
            ForEach(available) { record in
                Button(record.name) {
                    group = draft.groups.count
                    draft.groups.append(.init(name:record.name,bodies:[record.id]))
                }
            }
        }.disabled(available.isEmpty || draft.groups.count >= 32)
        if draft.groups.indices.contains(group) {
            Picker("Link",selection:$group) {
                ForEach(draft.groups.indices,id:\.self) { i in Text("\(i+1)  \(draft.groups[i].name)").tag(i) }
            }
            let g = draft.groups[group]
            TextField("Group name",text:Binding(get:{ g.name },set:{ if draft.groups.indices.contains(group) { draft.groups[group].name = $0 } }))
            Menu("Attach another body…") {
                ForEach(available) { record in
                    Button(record.name) { draft.groups[group].bodies.append(record.id) }
                }
            }.disabled(available.isEmpty)
            ForEach(g.bodies,id:\.self) { id in
                let inUse = draft.constraints.contains { $0.a.body == id || $0.b.body == id }
                HStack {
                    Text(records.first(where:{$0.id == id})?.name ?? id.description)
                    Spacer()
                    Button {
                        if g.bodies.count == 1 {
                            draft.groups.remove(at:group)
                            group = max(0,group-1)
                        } else { draft.groups[group].bodies.removeAll { $0 == id } }
                    } label:{ Image(systemName:"minus.circle") }
                        .disabled(inUse).help(inUse ? "Remove the constraints on this body first." : "Detach body")
                }
            }
        }
    }

    @ViewBuilder private func constraints(_ solution:Model.Solution?) -> some View {
        if draft.groups.isEmpty { Text("Create a rigid group first.").foregroundStyle(.secondary) }
        HStack {
            CasePicker("New constraint", selection: $next) { $0.rawValue.capitalized }.labelsHidden()
            Button("Add") { add() }.disabled(draft.groups.isEmpty || draft.constraints.count >= 128)
        }
        if draft.constraints.indices.contains(row) {
            let i = row, c = draft.constraints[i]
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("#\(i + 1)  \(c.kind.rawValue.capitalized)").font(.headline)
                    Spacer()
                    Button(role: .destructive) { draft.constraints.remove(at: i); row = max(0, i - 1) } label: { Image(systemName: "trash") }
                }
                if c.kind.usesValue {
                    LabeledContent("Value · mm") {
                        TextField("mm", value: .map($draft.constraints, get: { $0.indices.contains(i) ? $0[i].value ?? 0 : 0 },
                                                    set: { if $0.indices.contains(i) { $0[i].value = $1 } }), format: .number)
                    }
                }
                endpoint(i, c.a, true, c.kind.usesAxis)
                endpoint(i, c.b, false, c.kind.usesAxis && ![.slider, .offset].contains(c.kind))
                Text("Points are authored world XYZ in mm. Axes are directions.").font(.caption)
            }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }
        ForEach(draft.constraints.indices, id: \.self) { i in
            let c = draft.constraints[i]
            Button {
                row = i
                if let id = c.b.body ?? c.a.body, let n = draft.groups.firstIndex(where: { $0.bodies.contains(id) }) { group = n }
            } label: {
                HStack {
                    Text("#\(i + 1)  \(c.kind.rawValue.capitalized)")
                    Spacer()
                    if solution?.redundant.contains(i + 1) == true { Text("Redundant").foregroundStyle(.orange) }
                    else { Text("\(index(c.a.body)) → \(index(c.b.body))").foregroundStyle(.secondary) }
                }.padding(6).background(row == i ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain)
        }
    }

    private func index(_ body:CADID?) -> String {
        guard let body,let i = draft.groups.firstIndex(where:{$0.bodies.contains(body)}) else { return "Ground" }
        return String(i+1)
    }

    private func add() {
        guard draft.groups.indices.contains(group), let id = draft.groups[group].bodies.first else { return }
        let p = centers[id] ?? .zero
        let axis: Point? = next.usesAxis ? [0,0,1] : nil
        let second: Point? = next == .universal ? [1,0,0] : ([.slider,.offset].contains(next) ? nil:axis)
        let a = Model.Anchor(point:next == .distance ? p-[10,0,0] : p,axis:axis)
        let b = Model.Anchor(body:id,point:p,axis:second)
        row = draft.constraints.count
        draft.constraints.append(.init(kind:next,a:a,b:b,value:next.usesValue ? (next == .distance ? 10:0) : nil))
    }

    private func endpoint(_ i:Int,_ anchor:Model.Anchor,_ first:Bool,_ usesAxis:Bool) -> some View {
        let path = first ? \Model.Constraint.a : \Model.Constraint.b
        func update(_ change:(inout Model.Anchor)->Void) {
            if draft.constraints.indices.contains(i) { change(&draft.constraints[i][keyPath:path]) }
        }
        return VStack {
            Picker(first ? "A":"B",selection:Binding(get:{ anchor.body },set:{ id in update { $0.body = id } })) {
                Text("Ground").tag(CADID?.none)
                ForEach(draft.groups.indices,id:\.self) { n in
                    let g = draft.groups[n]
                    Text("\(n+1)  \(g.name)").tag(g.bodies.contains(where:{$0 == anchor.body}) ? anchor.body : g.bodies.first)
                }
            }
            ForEach(0..<(usesAxis ? 2:1),id:\.self) { r in
                HStack {
                    Text(r == 0 ? "Point":"Axis").font(.caption).frame(width:32)
                    ForEach(0..<3,id:\.self) { k in
                        TextField(["X","Y","Z"][k],value:Binding(get:{ r == 0 ? anchor.point[k] : anchor.axis?[k] ?? 0 },
                            set:{ v in update { if r == 0 { $0.point[k] = v } else { $0.axis?[k] = v } } }),format:.number)
                    }
                }
            }
        }
    }
}

private struct MechanismDiagram: View {
    typealias Point = SIMD3<Double>
    @Binding var model: AssemblyMechanism
    let solution: AssemblyMechanism.Solution?
    let centers: [CADID:Point]
    let plane: Int
    @Binding var group: Int
    @Binding var row: Int
    @Binding var issue: String
    struct Handle { let point: Point; let body: CADID?; let group, rule: Int?; let world: Point }
    struct Projection {
        let u, v: Int; let size: CGSize; let center: Point; let scale: Double
        func project(_ point: Point) -> CGPoint {
            let d = (point - center) * scale
            return CGPoint(x: size.width / 2 + d[u], y: size.height / 2 - d[v])
        }
    }
    @State private var drag:(Handle, Projection)?

    var handles:[Handle] {
        let poses = solution?.placements ?? [:]
        var points = [Handle]()
        func add(_ p:Point, _ body:CADID?, _ rule:Int?) {
            let index = body.flatMap { id in model.groups.firstIndex(where:{$0.bodies.contains(id)}) }
            let world = body.flatMap { poses[$0] }?.point(p) ?? p
            points.append(.init(point:p,body:body,group:index,rule:rule,world:world))
        }
        for g in model.groups {
            if let id = g.bodies.first, let center = centers[id] { add(center,id,nil) }
        }
        for (i,c) in model.constraints.enumerated() {
            add(c.a.point,c.a.body,i)
            add(c.b.point,c.b.body,i)
        }
        return points
    }

    func projection(_ size:CGSize,_ points:[Handle]) -> Projection {
        let u = plane == 2 ? 1:0, v = plane == 0 ? 1:2
        var lo = points.first?.world ?? .zero, hi = lo
        for h in points { lo = simd_min(lo,h.world);hi = simd_max(hi,h.world) }
        let span = hi-lo
        let scale = max(0.01,min((size.width-88)/max(span[u],10),(size.height-88)/max(span[v],10)))
        return .init(u:u,v:v,size:size,center:(lo+hi)*0.5,scale:scale)
    }

    var body: some View {
        GeometryReader { proxy in
            let points = handles
            let view = drag?.1 ?? projection(proxy.size,points)
            Canvas { context,size in
                let mid = CGPoint(x:size.width/2,y:size.height/2)
                if points.isEmpty {
                    context.draw(Text("Add a group to start a linkage").foregroundColor(.white),at:mid)
                }
                var grid = Path()
                for i in -12...12 {
                    let t = CGFloat(i*24)
                    grid.move(to:.init(x:mid.x+t,y:0))
                    grid.addLine(to:.init(x:mid.x+t,y:size.height))
                    grid.move(to:.init(x:0,y:mid.y+t))
                    grid.addLine(to:.init(x:size.width,y:mid.y+t))
                }
                context.stroke(grid,with:.color(.white.opacity(0.055)),lineWidth:1)
                for h in points where h.rule != nil {
                    let p = view.project(h.world)
                    if let index = h.group, let origin = points.first(where:{$0.group == index && $0.rule == nil}) {
                        var link = Path()
                        link.move(to:view.project(origin.world)); link.addLine(to:p)
                        context.stroke(link,with:.color(group == index ? .orange:.cyan),lineWidth:3)
                    }
                }
                for i in model.constraints.indices {
                    let pair = points.filter { $0.rule == i }
                    guard pair.count == 2 else { continue }
                    var line = Path()
                    line.move(to:view.project(pair[0].world));line.addLine(to:view.project(pair[1].world))
                    context.stroke(line,with:.color(i == row ? .mint:.white.opacity(0.5)),style:.init(lineWidth:2,dash:[5,4]))
                }
                for h in points where h.rule != nil {
                    let p = view.project(h.world)
                    let box = CGRect(x:p.x-6,y:p.y-6,width:12,height:12)
                    if h.body == nil {
                        context.stroke(Path(box.insetBy(dx:-3,dy:-3)),with:.color(.white),lineWidth:1.5)
                    } else {
                        context.fill(Path(ellipseIn:box),with:.color(h.rule == row ? .mint:.cyan))
                    }
                }
                for h in points where h.rule == nil {
                    guard let i = h.group else { continue }
                    let p = view.project(h.world)
                    let dot = Path(ellipseIn:.init(x:p.x-11,y:p.y-11,width:22,height:22))
                    context.fill(dot,with:.color(i == group ? .orange:.cyan))
                    context.draw(Text(String(i+1)).font(.caption.bold()).foregroundColor(.black),at:p)
                }
            }
            .background(Color(red:0.052,green:0.09,blue:0.15),in:RoundedRectangle(cornerRadius:12))
            .clipShape(RoundedRectangle(cornerRadius:12))
            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                if drag == nil {
                    func distance(_ h:Handle) -> CGFloat {
                        let p = view.project(h.world)
                        return hypot(p.x-value.startLocation.x,p.y-value.startLocation.y)
                    }
                    guard let h = points.filter({$0.group != nil}).min(by:{ distance($0)<distance($1) }),
                          distance(h)<16,let i = h.group else { return }
                    group = i
                    if let n = h.rule { row = n }
                    drag = (h,view)
                }
                guard let (h,projection) = drag,let id = h.body,
                      abs(value.translation.width)+abs(value.translation.height)>1 else { return }
                var destination = h.world
                destination[projection.u] += value.translation.width/projection.scale
                destination[projection.v] -= value.translation.height/projection.scale
                do {
                    model = try model.solve(drag:.init(body:id,point:h.point,to:destination)).mechanism
                    issue = ""
                } catch { issue = error.localizedDescription }
            }.onEnded { _ in drag = nil })
        }
    }
}
