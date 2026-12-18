import MacCadCore
import MacCadSketch
import SwiftUI
import simd

private extension SpatialSketch {
    /// Releasing a dimension should leave the geometry where the user saw it.
    /// Construction points store offsets, so keep those relative to their anchors.
    mutating func retainPose(_ points: [Point]) {
        for i in stations.indices where stations[i].link == nil {
            stations[i].point = points[i]
        }
    }
}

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
    var expressions: [FeatureExpression] = []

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
        var edit = Self(value, sources: f.inputs.compactMap(\.producer), editing: f.id)
        edit.expressions = f.expressions
        return edit
    }

    /// Master station numbers are external references, unlike constraints local to a route.
    static func checkNumbering(_ id:CADID, firstChanged:Int, expressions:[FeatureExpression],
                               in manifest:PartManifest) throws {
        let driven = expressions.contains { expression in
            if case .stationCoordinate(let n,_) = expression.field { return n >= firstChanged }
            return false
        }
        let used = manifest.features.contains { f in
            guard f.inputs.contains(.featureSource(id)) else { return false }
            if case .spatial(.member(let m)) = f.parameters {
                return m.references.contains { $0 >= firstChanged }
            }
            if case .spatial(.path(let p)) = f.parameters {
                return p.constraints?.contains { $0.pin?.source == id && ($0.pin?.station ?? 0) >= firstChanged } == true
            }
            return false
        }
        guard !used && !driven else {
            throw SketchError.invalid("This would renumber a referenced station. Append at the end or detach the affected links first.")
        }
    }

    @MainActor func apply(_ document: SceneDocument, revision: UInt64, preview: Bool) async throws -> PartEvaluation {
        guard document.canStartFeature, !document.isExporting else { throw MCPFailure("Finish the active edit first.") }
        var package = document.part.package
        var sources = self.sources
        if case .path(let path) = value { sources = path.pinSources }
        let inputs = sources.map(FeatureInput.featureSource)
        if editing {
            guard let index = package.manifest.features.firstIndex(where: { $0.id == id }),
                  let old = Self.existing(package.manifest.features[index]), old.value.isCompatible(with: value),
                  package.manifest.features[index].enabled else { throw MCPFailure("Select an enabled \(value.title) to edit.") }
            if case .path = value { package.manifest.features[index].expressions = expressions }
            package.manifest.features[index].parameters = .spatial(value)
            package.manifest.features[index].inputs = inputs
            if let name { package.manifest.features[index].name = name }
        } else {
            let owner = sources.first.flatMap { source in package.manifest.features.first { $0.id == source }?.componentID }
            var feature = Feature(.spatial(value), inputs: inputs, name: name, id: id,
                                  componentID: sources.isEmpty ? document.activeComponentID : owner)
            feature.expressions = expressions
            package.manifest.features.append(feature)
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
    private static let spatialStation = modelingObject([
        "point":spatialPoint, "length":number, "equalLength":boolean, "reference":integer,
        "relation":choice(SpatialSketch.Relation.allCases.map(\.rawValue)), "angleDegrees":number,
        "bendRadius":number, "tangent":spatialPoint,
        "link":modelingObject(["kind":choice(SpatialSketch.Link.Kind.allCases.map(\.rawValue)),
            "source":integer,"pivot":integer,"axis":choice(["x","y","z"]),"degrees":number,"fraction":number],
            requiring:["kind","source"])
    ], requiring:["point"])
    private static let spatialConstraint = modelingObject([
        "kind":choice(SpatialSketch.Constraint.Kind.allCases.map(\.rawValue)),
        "stations":["type":"array","items":integer,"minItems":1,"maxItems":4] as Object,
        "point":spatialPoint, "value":number,
        "pin":modelingObject(["source":string,"u":number,"v":number,"offset":number,
                              "station":integer,"translation":spatialPoint], requiring:["source"])
    ], requiring:["kind","stations"])
    static let sketch3DTool = tool("sketch_3d", """
    Create with stations in component mm. Omit a duplicate endpoint on closed loops. Smooth uses Hermite tangents.
    Set smooth:false for tangent bendRadius at straight route corners. The returned schedule includes true straight
    lengths, arc lengths and tangent points. Reference an earlier leg by its 1-based ending station (default previous)
    for parallel, perpendicular, angle with angleDegrees, or equalLength. Length is the incoming sharp chord.
    Supply featureID alone with document and revision to inspect. Supply stations to replace, or stationNumber and
    station for one complete replacement station. Unspecified smooth and closed settings are preserved on edits.
    For a link, point is a translation after applying offset from source, between source and pivot by fraction,
    rotate by degrees about axis or mirror normal to axis. Optional pivot defaults to origin for rotate and mirror.
    Use earlier 1-based station numbers. Use stationAction insert before stationNumber (count+1 appends) or remove
    without station. Fully radiused routes return layout rows and layoutCSV with feed, signed roll and bend.
    Constraints use one-based stations in any order. Use fixed with point or a pin (surface feature source, u, v,
    signed normal offset in mm) or a skeleton pin {source:earlierSketchID,station:1,translation:[0,0,0]}.
    Supply coordinates to replace the driving mm expressions (station, axis x/y/z, formula), [] to detach.
    These drive authored points or link offsets before constraints. fixX/Y/Z take value. distance and signed deltaX/Y/Z use two points, midpoint and
    pointOnLine put the first point on the other two. For equalLength, parallel, perpendicular and angle (degrees)
    use pairs AB and CD. Coplanar uses four points. Supply constraints:[] to clear, or constraintAction append,
    replace or remove with constraintNumber for existing rows. Drag a station with drag:{station,to:[x,y,z]}.
    Inspect solution for degreesOfFreedom, per-point mobility, redundant rows and residual. Preview tests dependents.
    """, ["revision":integer,"name":string,"featureID":string,"preview":boolean,"smooth":boolean,"closed":boolean,
           "constraints":["type":"array","items":spatialConstraint,"maxItems":128] as Object,
           "coordinates":["type":"array","maxItems":192,"items":modelingObject(
               ["station":integer,"axis":choice(["x","y","z"]),"formula":string],
               requiring:["station","axis","formula"])] as Object,
           "constraint":spatialConstraint,"constraintNumber":integer,
           "constraintAction":choice(["append","replace","remove"]),
           "drag":modelingObject(["station":integer,"to":spatialPoint],requiring:["station","to"]),
           "station":spatialStation,"stationNumber":integer,"stationAction":choice(["replace","insert","remove"]),
           "stations":["type":"array","minItems":2,"maxItems":64,"items":spatialStation] as Object],
        requiring:["revision"])

    func sketch3D(_ args: Arguments, in document: SceneDocument) async throws -> Object {
        try requireRevision(args,in:document)
        let id: CADID? = try args.optional("featureID")
        var existing: SpatialSketch?
        if let id {
            guard let feature = document.part.package.manifest.features.first(where:{ $0.id == id }), feature.enabled,
                  case .spatial(.path(let path)) = feature.parameters else { throw MCPFailure("Choose an enabled 3D sketch.") }
            existing = path
        }
        let stations: [SpatialSketch.Station]? = try args.optional("stations")
        var sketch = try SpatialSketch(stations ?? existing?.stations ?? [],
                                       smooth: args.optional("smooth") ?? existing?.smooth ?? true,
                                       closed: args.optional("closed") ?? existing?.closed ?? false,
                                       constraints: existing?.constraints)
        let single = ["station","stationNumber","stationAction"].contains { args.values[$0] != nil }
        if single {
            let number: Int = try args.required("stationNumber")
            let action: String = try args.optional("stationAction") ?? "replace"
            guard existing != nil, stations == nil, number > 0,
                  number <= sketch.stations.count + (action == "insert" ? 1 : 0) else {
                throw MCPFailure("Use a valid 1-based station number without a second station list.")
            }
            if action != "replace", let id {
                let manifest = document.part.package.manifest
                try SpatialEdit.checkNumbering(id,firstChanged:number,
                    expressions:manifest.features.first(where:{ $0.id == id })?.expressions ?? [],in:manifest)
            }
            switch action {
            case "insert": try sketch.changeStation(at:number-1,inserting:args.required("station") as SpatialSketch.Station)
            case "replace": sketch.stations[number-1] = try args.required("station")
            case "remove":
                guard args.values["station"] == nil else { throw MCPFailure("Omit station when removing a point.") }
                try sketch.changeStation(at:number-1,inserting:nil)
            default: throw MCPFailure("Choose insert, replace or remove.")
            }
        }
        let rules: [SpatialSketch.Constraint]? = try args.optional("constraints")
        let singleRule = ["constraint","constraintNumber","constraintAction"].contains { args.values[$0] != nil }
        if rules != nil || singleRule {
            guard !single || (args.values["stationAction"] as? String ?? "replace") == "replace" else {
                throw MCPFailure("Insert or remove a station separately so constraint numbers can be remapped.")
            }
        }
        if let existing, existing.constraints?.isEmpty == false, stations == nil, !single,
           rules?.isEmpty == true || args.values["constraintAction"] as? String == "remove" {
            sketch.retainPose(try existing.solved())
        }
        if let rules { sketch.constraints = rules.isEmpty ? nil : rules }
        if singleRule {
            guard existing != nil, rules == nil else {
                throw MCPFailure("Edit one constraint on an existing sketch or supply the whole constraints array.")
            }
            var current = sketch.constraints ?? []
            let action: String = try args.optional("constraintAction") ?? "replace"
            let number: Int? = try args.optional("constraintNumber")
            if action == "append" {
                guard number == nil else { throw MCPFailure("Append does not use a constraint number.") }
                current.append(try args.required("constraint"))
            } else {
                guard let number, number > 0, number <= current.count else {
                    throw MCPFailure("Supply an existing one-based constraint number.")
                }
                if action == "remove" {
                    guard args.values["constraint"] == nil else { throw MCPFailure("Omit constraint when removing it.") }
                    current.remove(at:number-1)
                } else if action == "replace" {
                    current[number-1] = try args.required("constraint")
                } else { throw MCPFailure("Use append, replace or remove.") }
            }
            sketch.constraints = current.isEmpty ? nil : current
        }
        let manifest = document.part.package.manifest
        let surfaces = manifest.features
        let prior = surfaces.first { $0.id == id }?.expressions ?? []
        if let id, let existing, let stations, stations.count != existing.stations.count {
            try SpatialEdit.checkNumbering(id,firstChanged:1,expressions:prior,in:manifest)
        }
        let bindings: [SkeletonCoordinate] = try args.optional("coordinates") ?? SkeletonCoordinate.read(prior)
        let expressions = try SkeletonCoordinate.resolve(bindings,on:&sketch,existing:prior,in:manifest)
        let ownerID = id ?? sketch.pinSources.first
        let owner = ownerID.flatMap { selected in surfaces.first(where:{ $0.id == selected })?.componentID }
        sketch = try sketch.resolvingPins(in:document.part,owner:owner)
        if args.values["drag"] != nil {
            let drag = Arguments(values:try args.object("drag"))
            try sketch.drag(station:drag.required("station"),to:drag.required("to"))
            _ = try SkeletonCoordinate.resolve(bindings,on:&sketch,existing:prior,in:manifest)
        }
        var edit = try SpatialEdit(.path(sketch),sources:sketch.pinSources,editing:id, name:args.optional("name"))
        edit.expressions = expressions
        let preview = try args.optional("preview") ?? false
        let solution = try sketch.solve(), samples = try sketch.samples(subdivisions:40)
        let length = zip(samples,samples.dropFirst()).reduce(0.0) { $0 + simd_distance($1.0,$1.1) }
        let inspect = existing != nil && !single && !singleRule && rules == nil && !["stations","name","closed","smooth","drag","coordinates"].contains { args.values[$0] != nil }
        if !inspect {
            _ = try await edit.apply(document,revision:args.required("revision"),preview:preview)
        }
        var result: Object = ["revision":document.part.package.manifest.revision, "featureID":edit.id.description,
                             "preview":preview, "sketch":try json(sketch), "stationsMM":solution.points.map(vector),
                             "solution":try json(solution),
                             "coordinates":try json(bindings), "sampledLengthMM":length]
        if !sketch.smooth {
            let schedule = try sketch.schedule()
            result["schedule"] = try json(schedule)
            if let layout = schedule.layout {
                result["layout"] = try json(layout)
                result["layoutCSV"] = layout.csv
            }
        }
        return result
    }

}

extension SceneDocument {
    func startSpatialSketch() {
        spatialEditor = SpatialEdit(.path(SpatialSketch([.init([0,0,0]),.init([24,0,0]),.init([50,16,32]),.init([74,44,32])])))
    }
}

private extension SpatialSketch.Constraint.Kind {
    var title: String {
        switch self {
        case .fixed: "Fix position"
        case .fixX: "Fix X"
        case .fixY: "Fix Y"
        case .fixZ: "Fix Z"
        case .deltaX: "X distance"
        case .deltaY: "Y distance"
        case .deltaZ: "Z distance"
        case .equalLength: "Equal length"
        case .pointOnLine: "Point on line"
        default: rawValue.capitalized
        }
    }
    var guide: String {
        switch self {
        case .fixed: "Lock the point in component coordinates or follow an earlier surface."
        case .midpoint: "A lies halfway between B and C."
        case .pointOnLine: "A can slide along the line through B and C."
        case .coplanar: "D stays in the plane of A, B and C."
        case .angle: "Set the unsigned angle from A → B to C → D in degrees."
        case .equalLength, .parallel, .perpendicular: "Relate A → B to C → D. They can share an endpoint."
        case .deltaX, .deltaY, .deltaZ: "Signed change from A to B in millimeters."
        case .coincident: "Keep two nonadjacent points together."
        case .distance: "Straight-line distance from A to B in millimeters."
        default: "Lock a single coordinate in millimeters."
        }
    }
}

private extension SpatialSketch.Constraint {
    var displayName:String {
        if pin?.station != nil { return "Skeleton pin" }
        return pin == nil ? kind.title : "Surface pin"
    }
}

private struct SpatialRules: View {
    typealias Rule = SpatialSketch.Constraint
    typealias Kind = Rule.Kind
    @Binding var draft: SpatialSketch
    @Binding var index: Int
    @Binding var highlighted: Int?
    let solution: SpatialSketch.Solution?
    let sources: [Feature]
    @State private var next: Kind = .distance
    private var rules: [Rule] { draft.constraints ?? [] }

    var body: some View {
        VStack(alignment:.leading, spacing:10) {
            if let solution {
                HStack {
                    Image(systemName:solution.degreesOfFreedom == 0 ? "lock.fill" : "move.3d")
                    Text(solution.degreesOfFreedom == 0 ? "Fully constrained" :
                         solution.degreesOfFreedom == 1 ? "1 degree of freedom" : "\(solution.degreesOfFreedom) degrees of freedom")
                        .font(.headline.monospacedDigit())
                }.foregroundStyle(solution.degreesOfFreedom == 0 ? Color.mint : Color.primary)
                let mobility = solution.mobility[index]
                Text("Station \(index+1) · " + (mobility == 0 ? "Fixed" : "\(mobility) free direction\(mobility == 1 ? "" : "s")"))
                    .font(.callout).foregroundStyle(.secondary)
                if !solution.redundant.isEmpty {
                    Label("Redundant " + solution.redundant.map { "#\($0)" }.joined(separator:", "),
                          systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                }
            } else {
                Label("Check constraints",systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            HStack {
                Picker("New constraint",selection:$next) {
                    ForEach(Kind.allCases,id:\.self) { kind in
                        Text(kind.title).tag(kind).disabled(minimumStations(kind)>draft.stations.count)
                    }
                }.labelsHidden()
                Button("Add") {
                    append(next)
                }.disabled(rules.count>=128 || minimumStations(next)>draft.stations.count)
            }
            if let i = highlighted, rules.indices.contains(i) {
                fields(i,rules[i]).padding(10).background(.quaternary,in:RoundedRectangle(cornerRadius:9))
            }
            if rules.isEmpty {
                Text("Select a point on the model. Add a constraint, then choose the numbered stations it relates.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Constraints · \(rules.count)").font(.headline)
                ForEach(rules.indices,id:\.self) { i in
                    let rule = rules[i]
                    Button {
                        highlighted = i
                        if let station = rule.stations.first { index = station-1 }
                    } label: {
                        HStack(spacing:6) {
                            Text("#\(i+1)").monospacedDigit().foregroundStyle(.secondary)
                            Text(rule.displayName)
                            Spacer()
                            Text(rule.stations.map(String.init).joined(separator:" · ")).font(.caption.monospacedDigit())
                            if solution?.redundant.contains(i+1) == true {
                                Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
                            }
                        }.padding(6).contentShape(Rectangle())
                         .background(highlighted == i ? Color.accentColor.opacity(0.2) : .clear,in:RoundedRectangle(cornerRadius:6))
                    }.buttonStyle(.plain)
                }
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func minimumStations(_ kind:Kind) -> Int {
        if kind.stationCount == 4 && kind != .coplanar { return 3 }
        return kind.stationCount
    }
    private func append(_ kind:Kind) {
        let n = draft.stations.count
        let order = (0..<4).map { (index+$0)%n+1 }
        let ids = kind.stationCount == 4 && kind != .coplanar
            ? [order[0],order[1],order[1],order[2]] : Array(order.prefix(kind.stationCount))
        let points = solution?.points ?? draft.stations.map(\.point)
        let p = points[index], d = points[order[1]-1]-p
        var rule = Rule(kind,stations:ids)
        switch kind {
        case .fixed: rule.point = p
        case .fixX: rule.value = p.x
        case .fixY: rule.value = p.y
        case .fixZ: rule.value = p.z
        case .deltaX: rule.value = d.x
        case .deltaY: rule.value = d.y
        case .deltaZ: rule.value = d.z
        case .distance: rule.value = simd_length(d)
        case .angle: rule.value = 90
        default: break
        }
        highlighted = rules.count
        draft.constraints = rules + [rule]
    }
    private func update(_ i:Int,_ change:(inout Rule)->Void) {
        guard var all = draft.constraints, all.indices.contains(i) else { return }
        change(&all[i])
        if let pin = all[i].pin, let source = sources.first(where:{$0.id == pin.source}),
           case .spatial(.surface(let surface)) = source.parameters,
           let sample = try? surface.probe(atU:pin.u,atV:pin.v) {
            all[i].point = sample.positionMM + sample.normal*pin.offset
        }
        draft.constraints = all
    }
    private func fields(_ i:Int,_ rule:Rule) -> some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("#\(i+1)  \(rule.kind.title)").font(.headline)
                Spacer()
                Button(role:.destructive) {
                    var copy = rules
                    guard copy.indices.contains(i) else { return }
                    copy.remove(at:i)
                    highlighted = copy.isEmpty ? nil : min(i,copy.count-1)
                    if let solution { draft.retainPose(solution.points) }
                    draft.constraints = copy.isEmpty ? nil : copy
                } label: { Image(systemName:"trash") }.help("Remove this constraint")
            }
            Text(rule.kind.guide).font(.caption)
            Grid(alignment:.leading,horizontalSpacing:6) {
                ForEach(0..<((rule.stations.count+1)/2),id:\.self) { row in
                    GridRow {
                        ForEach(0..<2,id:\.self) { col in
                            let j = row*2+col
                            if rule.stations.indices.contains(j) {
                                Picker(["A","B","C","D"][j],selection:Binding(get:{rule.stations[j]},set:{ number in
                                    update(i) { if $0.stations.indices.contains(j) { $0.stations[j] = number } }
                                    index = number-1
                                })) {
                                    ForEach(1...draft.stations.count,id:\.self) { Text("\($0)").tag($0) }
                                }
                            }
                        }
                    }
                }
            }
            if let value = rule.value {
                LabeledContent(rule.kind == .angle ? "Degrees" : "Value · mm") {
                    TextField("Value",value:Binding(get:{value},set:{ v in update(i) { $0.value=v } }),format:.number)
                }
            }
            if rule.kind == .fixed { fixed(i,rule) }
        }
    }
    @ViewBuilder private func fixed(_ i:Int,_ rule:Rule) -> some View {
        if !sources.isEmpty {
            Picker("Target",selection:Binding(get:{rule.pin?.source}, set:{ id in
                update(i) { item in item.pin = id.map { source in
                    if case .spatial(.path)? = sources.first(where:{ $0.id == source })?.parameters {
                        return SpatialSketch.Pin(source:source,station:1)
                    }
                    return SpatialSketch.Pin(source:source,u:0.5,v:0.5)
                } }
            })) {
                Text("Coordinates").tag(CADID?.none)
                ForEach(sources,id:\.id) { feature in
                    Text("\(feature.name) · \(feature.id.description.prefix(6))").tag(Optional(feature.id))
                }
            }
        }
        if let pin = rule.pin, let station = pin.station,
           case .spatial(.path(let master))? = sources.first(where: { $0.id == pin.source })?.parameters {
            Picker("Master station",selection:Binding(get:{station},set:{ n in update(i) { $0.pin?.station = n } })) {
                ForEach(master.stations.indices,id:\.self) { j in Text("\(j+1)").tag(j+1) }
            }
            Text("Offset from master · mm").font(.caption)
            HStack {
                ForEach(0..<3,id:\.self) { j in
                    TextField(["X","Y","Z"][j],value:Binding(get:{pin.translation?[j] ?? 0},set:{ v in
                        update(i) { $0.pin?.translation?[j] = v }
                    }),format:.number)
                }
            }
        } else if let pin = rule.pin {
            HStack {
                ForEach(0..<3,id:\.self) { j in
                    let key = [\SpatialSketch.Pin.u,\.v,\.offset][j]
                    VStack(alignment:.leading) {
                        Text(["U","V","Offset mm"][j]).font(.caption)
                        TextField("Value",value:Binding(get:{pin[keyPath:key]},set:{ v in
                            update(i) { $0.pin?[keyPath:key]=v }
                        }),format:.number)
                    }
                }
            }
        } else {
            HStack {
                ForEach(0..<3,id:\.self) { j in
                    VStack(alignment:.leading) {
                        Text(["X","Y","Z"][j]).font(.caption)
                        TextField("mm",value:Binding(get:{rule.point?[j] ?? 0},set:{ v in
                            update(i) { $0.point?[j]=v }
                        }),format:.number)
                    }
                }
            }
        }
    }
}

struct SpatialEditor: View {
    @ObservedObject var document: SceneDocument
    let edit: SpatialEdit
    @State private var draft: SpatialSketch
    @State private var coordinates: [SkeletonCoordinate]
    @State private var constraints = false
    @State private var highlighted: Int?
    @State private var index = 0
    @State private var revision: UInt64
    @State private var error = ""
    @State private var working = false
    @Environment(\.dismiss) var dismiss

    init(document: SceneDocument, edit: SpatialEdit) {
        self.document = document; self.edit = edit
        _revision = State(initialValue: document.part.package.manifest.revision)
        _coordinates = State(initialValue: SkeletonCoordinate.read(edit.expressions))
        if case .path(let p) = edit.value {
            _draft = State(initialValue:p)
            if p.constraints?.isEmpty == false {
                _constraints = State(initialValue:true)
                _highlighted = State(initialValue:0)
            }
        }
        else { _draft = State(initialValue:SpatialSketch([])) }
    }
    private var owner: CADID? {
        if edit.editing { return document.part.package.manifest.features.first(where:{$0.id == edit.id})?.componentID }
        return document.activeComponentID
    }
    private var surfaces: [Feature] {
        let manifest = document.part.package.manifest, active = owner
        let root = manifest.components.first?.id
        return manifest.features.prefix(while:{$0.id != edit.id}).filter { f in
            switch f.parameters {
            case .spatial(.surface), .spatial(.path):
                return document.part.states[f.id] == .valid && (f.componentID ?? root) == (active ?? root)
            default: return false
            }
        }
    }
    private var selection: SpatialSketch.Constraint? {
        guard constraints, let i = highlighted, let list = draft.constraints, list.indices.contains(i) else { return nil }
        return list[i]
    }
    private func resolved() throws -> SpatialSketch {
        var path = draft
        _ = try SkeletonCoordinate.resolve(coordinates,on:&path,existing:edit.expressions,in:document.part.package.manifest)
        return try path.resolvingPins(in:document.part,owner:owner)
    }

    var body: some View {
        let geometry = Result { try resolved() }
        let check = Result { try geometry.get().solve() }
        let solution = try? check.get()
        return VStack(alignment:.leading,spacing:16) {
            Label("3D Sketch", systemImage:"point.3.connected.trianglepath.dotted").font(.title2.bold())
            HStack(alignment:.top,spacing:18) {
                SpatialCanvas(sketch:$draft,index:$index,error:$error,solution:solution,rule:selection,
                              resolved:(try? geometry.get()) ?? draft)
                    .frame(minWidth:425,minHeight:360)
                VStack(alignment:.leading) {
                    Picker("Edit",selection:$constraints) {
                        Text("Stations").tag(false)
                        Text("Constraints").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                    if case .failure(let issue) = check {
                        Text(issue.localizedDescription).font(.callout).foregroundStyle(.orange)
                            .lineLimit(4).help(issue.localizedDescription)
                    }
                    ScrollView {
                        if constraints {
                            SpatialRules(draft:$draft,index:$index,highlighted:$highlighted,
                                         solution:solution,sources:surfaces).padding(.trailing,6)
                        } else { inspector.padding(.trailing,6) }
                    }
                }.frame(width:275)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).lineLimit(3).help(error) }
            HStack {
                Toggle("Smooth", isOn:Binding(get:{draft.smooth},set:{ new in
                    draft.smooth = new
                    for i in draft.stations.indices {
                        if new { draft.stations[i].bendRadius = nil }
                        else { draft.stations[i].tangent = nil }
                    }
                }))
                Toggle("Close loop",isOn:$draft.closed)
                    .onChange(of:draft.closed) { _, closed in
                        if !closed {
                            draft.stations[0].bendRadius = nil
                            draft.stations[draft.stations.count-1].bendRadius = nil
                        }
                    }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply",action:apply).keyboardShortcut(.defaultAction).disabled(solution == nil)
            }
        }.padding(20).frame(width:800,height:560).disabled(working)
        .onChange(of:draft) { _,_ in error = "" }
        .onChange(of:constraints) { _, open in
            if open, highlighted == nil, draft.constraints?.isEmpty == false { highlighted = 0 }
        }
    }
    private var inspector: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker("Station",selection:$index) {
                    ForEach(draft.stations.indices,id:\.self) { i in Text("\(i+1) of \(draft.stations.count)").tag(i) }
                }
                Button { changeStation(inserting:true) } label:{ Image(systemName:"plus") }
                    .disabled(draft.stations.count>=64).help("Insert a station after this one")
                Button { changeStation(inserting:false) } label:{ Image(systemName:"minus") }
                    .disabled(draft.stations.count <= (draft.closed ? 3 : 2)).help("Delete station")
            }
            if index > 0 { construction }
            Text(draft.stations[index].link == nil ? "Position · mm" : "Offset · mm").font(.headline)
            vector(Binding(get:{draft.stations[index].point}, set:{draft.stations[index].point=$0}))
            SkeletonCoordinateFields(coordinates:$coordinates,number:index+1).id(index)
            if index>0, draft.stations[index].link == nil { incoming }
            if !draft.smooth, canBend { bendControls }
            if draft.smooth {
                Toggle("Set tangent",isOn:Binding(get:{draft.stations[index].tangent != nil},set:{draft.stations[index].tangent = $0 ? [15,0,0] : nil}))
                if draft.stations[index].tangent != nil {
                    vector(Binding(get:{draft.stations[index].tangent ?? .zero},set:{draft.stations[index].tangent=$0}))
                }
            }
            if let p = try? resolved().solved()[index] {
                Text(String(format:"Solved   %.2f   %.2f   %.2f",p.x,p.y,p.z)).font(.caption.monospacedDigit())
            }
            if !draft.smooth { schedule }
            if (try? resolved().solved()) != nil, case .failure(let issue) = Result(catching:{ try resolved().samples() }) {
                Text(issue.localizedDescription).font(.callout).foregroundStyle(.orange)
            }
        }.textFieldStyle(.roundedBorder)
    }
    private var canBend: Bool { draft.closed || (index > 0 && index+1 < draft.stations.count) }

    private func changeStation(inserting: Bool) {
        do {
            let points = (try? resolved().solved()) ?? draft.stations.map(\.point)
            let p = points[index]
            let next = index+1 < points.count ? points[index+1] : p + [20,20,0]
            let n = index + (inserting ? 2 : 1)
            if coordinates.contains(where: { $0.station >= n }) {
                throw SketchError.invalid("Clear the affected driving expressions before renumbering stations.")
            }
            try SpatialEdit.checkNumbering(edit.id,firstChanged:n,expressions:[],in:document.part.package.manifest)
            try draft.changeStation(at:index + (inserting ? 1 : 0), inserting:inserting ? .init((p+next)/2) : nil)
            index = inserting ? index+1 : max(0,index-1)
            error = ""
        } catch { self.error = error.localizedDescription }
    }

    private var construction: some View {
        let link = draft.stations[index].link
        return VStack(alignment:.leading,spacing:8) {
            Picker("Position",selection:Binding(get:{draft.stations[index].link?.kind},set:{ place($0) })) {
                Text("Coordinates").tag(SpatialSketch.Link.Kind?.none)
                ForEach(SpatialSketch.Link.Kind.allCases,id:\.self) { kind in
                    if index > 1 || kind != .between { Text(kind.rawValue.capitalized).tag(Optional(kind)) }
                }
            }
            if let link {
                Picker("Source",selection:linkField(\.source,link.source)) {
                    ForEach(1...max(index,1),id:\.self) { Text("Station \($0)").tag($0) }
                }
                if link.kind != .offset {
                    Picker(link.kind == .between ? "Toward" : "Through",selection:linkField(\.pivot,link.pivot)) {
                        if link.kind != .between { Text("Origin").tag(Int?.none) }
                        ForEach(1...max(index,1),id:\.self) { Text("Station \($0)").tag(Optional($0)) }
                    }
                }
                if let axis = link.axis {
                    Picker(link.kind == .rotate ? "Axis" : "Plane normal",selection:linkField(\.axis,axis)) {
                        ForEach(SpatialSketch.Link.Axis.allCases,id:\.self) { Text($0.rawValue.uppercased()).tag(Optional($0)) }
                    }.pickerStyle(.segmented)
                }
                if link.kind == .rotate {
                    LabeledContent("Rotation °") { TextField("Degrees",value:linkField(\.degrees,link.degrees),format:.number) }
                }
                if link.kind == .between {
                    LabeledContent("Fraction") { TextField("0–1",value:linkField(\.fraction,link.fraction),format:.number) }
                }
                Button("Zero offset") { draft.stations[index].point = .zero }
            }
        }
    }
    private func linkField<T>(_ key:WritableKeyPath<SpatialSketch.Link,T>,_ fallback:T) -> Binding<T> {
        Binding(get:{draft.stations[index].link?[keyPath:key] ?? fallback},
                set:{draft.stations[index].link?[keyPath:key] = $0})
    }
    private func place(_ kind: SpatialSketch.Link.Kind?) {
        guard index > 0 else { return }
        var s = draft.stations[index]
        let points = (try? resolved().solved()) ?? draft.stations.map(\.point)
        s.point = points[index]
        s.relation = nil; s.reference = nil; s.length = nil; s.equalLength = nil; s.angleDegrees = nil
        switch kind {
        case .none: s.link = nil
        case .offset:
            s.link = .init(.offset,source:index)
            s.point -= points[index-1]
        case .between:
            s.link = .init(.between,source:1,pivot:index,fraction:0.5)
            s.point = .zero
        case .rotate:
            s.link = .init(.rotate,source:index,axis:.z,degrees:90)
            s.point = .zero
        case .mirror:
            s.link = .init(.mirror,source:index,axis:.x)
            s.point = .zero
        }
        draft.stations[index] = s
    }

    private var incoming: some View {
        let station = draft.stations[index]
        let relation = station.relation ?? .free
        let linked = station.equalLength == true
        return VStack(alignment:.leading,spacing:9) {
            Picker("Incoming", selection:Binding(get:{draft.stations[index].relation ?? .free}, set:{ r in
                draft.stations[index].relation = r
                draft.stations[index].angleDegrees = r == .angle ? 45 : nil
                if ![.parallel,.perpendicular,.angle].contains(r), !linked { draft.stations[index].reference = nil }
            })) {
                ForEach(SpatialSketch.Relation.allCases,id:\.self) { r in
                    if index >= 2 || ![.angle,.parallel,.perpendicular].contains(r) {
                        Text(r.rawValue.capitalized).tag(r)
                    }
                }
            }
            if relation == .angle {
                LabeledContent("Turn °") {
                    TextField("Degrees",value:Binding(get:{draft.stations[index].angleDegrees ?? 45},
                        set:{draft.stations[index].angleDegrees=$0}),format:.number)
                }
            }
            if index >= 2 {
                Toggle("Match reference length",isOn:Binding(get:{draft.stations[index].equalLength == true},set:{ on in
                    draft.stations[index].equalLength = on ? true : nil
                    if on { draft.stations[index].length = nil }
                    else if ![.parallel,.perpendicular,.angle].contains(relation) { draft.stations[index].reference = nil }
                }))
                if linked || [.parallel,.perpendicular,.angle].contains(relation) {
                    Picker("Reference",selection:Binding(get:{draft.stations[index].reference ?? 0},
                        set:{draft.stations[index].reference = $0 == 0 ? nil : $0})) {
                        Text("Previous leg").tag(0)
                        ForEach(2...max(2,index),id:\.self) { n in Text("Leg \(n-1) → \(n)").tag(n) }
                    }
                }
            }
            if !linked {
                HStack {
                    Toggle("Length",isOn:Binding(get:{draft.stations[index].length != nil},set:{ on in
                        let p = (try? resolved().solved()) ?? draft.stations.map(\.point)
                        guard index > 0 else { return }
                        draft.stations[index].length = on ? simd_distance(p[index], p[index-1]) : nil
                    }))
                    if station.length != nil {
                        TextField("mm",value:Binding(get:{draft.stations[index].length ?? 0},set:{draft.stations[index].length=$0}),format:.number)
                    }
                }
            }
        }
    }

    @ViewBuilder private var bendControls: some View {
        HStack {
            Toggle("Bend radius",isOn:Binding(get:{draft.stations[index].bendRadius != nil},
                set:{draft.stations[index].bendRadius = $0 ? 5 : nil}))
            if draft.stations[index].bendRadius != nil {
                TextField("mm",value:Binding(get:{draft.stations[index].bendRadius ?? 0},
                    set:{draft.stations[index].bendRadius=$0}),format:.number)
            }
        }
        if let radius = draft.stations[index].bendRadius {
            Button("Use radius on all turns") {
                guard let p = try? resolved().solved() else { return }
                for i in p.indices where draft.closed || (i > 0 && i+1 < p.count) {
                    let a = p[i]-p[(i+p.count-1)%p.count], b = p[(i+1)%p.count]-p[i]
                    if simd_length(simd_cross(simd_normalize(a),simd_normalize(b))) > 1e-6 {
                        draft.stations[i].bendRadius = radius
                    }
                }
            }
        }
    }

    @ViewBuilder private var schedule: some View {
        if let route = try? resolved().schedule() {
            Divider()
            Text(String(format:"Centerline   %.3f mm",route.lengthMM)).font(.headline.monospacedDigit())
            if let layout = route.layout, !layout.rows.isEmpty {
                DisclosureGroup("Tube layout") {
                    Grid(alignment:.trailing,horizontalSpacing:9) {
                        GridRow { Text("Point"); Text("Feed mm"); Text("Roll °"); Text("Bend °") }
                        ForEach(layout.rows,id:\.station) { row in
                            GridRow {
                                Button("\(row.station)") { index = row.station-1 }.buttonStyle(.link)
                                Text(String(format:"%.2f",row.feedMM))
                                Text(String(format:"%.2f",row.rollDegrees))
                                Text(String(format:"%.2f",row.turnDegrees))
                            }
                        }
                    }.font(.caption.monospacedDigit())
                    Text(String(format:"Tail %.2f mm · First bend sets zero roll.",layout.tailMM)).font(.caption)
                    Button("Copy layout as CSV") {
                        let board = NSPasteboard.general
                        board.clearContents()
                        board.setString(layout.csv,forType:.string)
                    }
                }
            }
            DisclosureGroup("Bend schedule") {
                Grid(alignment:.trailing,horizontalSpacing:9) {
                    GridRow { Text("Leg"); Text("Run mm"); Text("Turn °"); Text("Arc mm") }
                    ForEach(route.legs,id:\.fromStation) { leg in
                        GridRow {
                            Text("\(leg.fromStation)–\(leg.toStation)")
                            Text(String(format:"%.2f",leg.straightMM))
                            Text(leg.bend.map { String(format:"%.1f",$0.turnDegrees) } ?? "–")
                            Text(leg.bend.map { String(format:"%.2f",$0.arcLengthMM) } ?? "–")
                        }
                    }
                }.font(.caption.monospacedDigit())
            }
        }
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
        var candidate=edit
        do {
            var path = try resolved()
            candidate.expressions = try SkeletonCoordinate.resolve(coordinates,on:&path,existing:edit.expressions,
                                                                   in:document.part.package.manifest)
            candidate.value = .path(path)
        }
        catch { self.error = error.localizedDescription; working=false;return }
        Task { @MainActor in
            defer { working = false }
            do { _ = try await candidate.apply(document,revision:revision,preview:false);dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// A press captures the selected point in a stack. Only a click without
/// a drag should advance the selection to the next point in that stack.
struct SpatialStationHit: Equatable {
    let pressed: Int
    let clicked: Int

    init?(_ points:[CGPoint], at location:CGPoint, selected:Int) {
        func distance(_ a:CGPoint, _ b:CGPoint) -> CGFloat { hypot(a.x-b.x,a.y-b.y) }
        let distances = points.map { distance($0,location) }
        guard let nearest = points.indices.min(by:{distances[$0]<distances[$1]}),
              distances[nearest] < 14 else { return nil }
        let stack = points.indices.filter { distance(points[$0],points[nearest]) < 2 }
        if let position = stack.firstIndex(of:selected) {
            pressed = selected
            clicked = stack[(position+1)%stack.count]
        } else {
            pressed = nearest
            clicked = nearest
        }
    }
}

private struct SpatialCanvas: View {
    @Binding var sketch: SpatialSketch
    @Binding var index: Int
    @Binding var error: String
    let solution: SpatialSketch.Solution?
    let rule: SpatialSketch.Constraint?
    let resolved: SpatialSketch
    @State private var yaw = 0.57
    @State private var pitch = 0.49
    @State private var orbit: SIMD2<Double>?
    @State private var drag: (point:SIMD3<Double>, scale:Double, center:SIMD3<Double>)?
    @State private var nextOnClick: Int?
    @State private var plane = 0
    @State private var snap = false
    @State private var pitchMM = 5.0
    private typealias P = SIMD3<Double>
    /// Give the active station priority when the view stacks points along
    /// the line of sight. Smaller dots keep crowded neighbors selectable.
    private func drawStations(_ ctx: inout GraphicsContext, at points:[CGPoint]) {
        let source = sketch.stations[index].link?.source
        var badges = [Int](), dots = [Int]()
        var order = [index]
        if let source, points.indices.contains(source-1), source-1 != index { order.append(source-1) }
        order.append(contentsOf:points.indices.filter { $0 != index && $0+1 != source })
        for i in order {
            let q = points[i]
            if badges.contains(where:{ hypot(points[$0].x-q.x,points[$0].y-q.y) < 22 }) {
                dots.append(i)
            } else { badges.append(i) }
        }
        for i in dots {
            let q = points[i]
            ctx.fill(Path(ellipseIn:CGRect(x:q.x-3,y:q.y-3,width:6,height:6)),with:.color(.white))
        }
        for i in badges.reversed() {
            let q = points[i], selected = i == index
            let marker = Path(ellipseIn:CGRect(x:q.x-10,y:q.y-10,width:20,height:20))
            let ink = Color(red:0.045,green:0.10,blue:0.16)
            let driven = rule?.stations.contains(i+1) == true || source == i+1
            let locked = solution?.mobility[i] == 0
            let accent: Color = selected ? .orange : driven ? .mint : locked ? .cyan : .white
            ctx.fill(marker,with:.color(selected ? accent : ink))
            ctx.stroke(marker,with:.color(accent),lineWidth:source == i+1 ? 2 : 1)
            let label = Text(String(i+1)).font(.system(size:11,weight:.bold,design:.rounded))
            ctx.draw(label.foregroundColor(selected ? ink : accent),at:q)
        }
    }
    var body: some View {
        let points = solution?.points ?? sketch.stations.map(\.point)
        let path = (try? resolved.samples(subdivisions:32)) ?? points
        // Include sharp construction intersections even when generous bend
        // radii move the actual path far inside those corners.
        let extent = path + points
        let low = extent.reduce(points[0],simd_min), high = extent.reduce(points[0],simd_max)
        let center = drag?.center ?? (low+high)/2
        let radius = max(10,extent.map { simd_distance($0,center) }.max() ?? 0)
        let u = P(cos(yaw),sin(yaw),0)
        let v = P(-sin(yaw)*sin(pitch),cos(yaw)*sin(pitch),cos(pitch))
        return GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let scale = drag?.scale ?? max(1,min(w-36,h-132))*0.5/radius
            let xy: (P) -> CGPoint = { p in
                CGPoint(x:w/2+simd_dot(p-center,u)*scale, y:h/2-9-simd_dot(p-center,v)*scale)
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
                        let delta = Double(i) * (snap ? pitchMM : radius/8)
                        var o = points[index]
                        if snap {
                            for k in 0..<3 where a[k]+b[k] != 0 { o[k] = (o[k]/pitchMM).rounded()*pitchMM }
                        }
                        line([o+delta*a-radius*b,o+delta*a+radius*b],.white.opacity(0.1),1)
                        line([o+delta*b-radius*a,o+delta*b+radius*a],.white.opacity(0.1),1)
                    }
                    line(points,.white.opacity(0.3),1)
                    if let link = sketch.stations[index].link, link.source > 0, link.source <= points.count {
                        line([points[link.source-1],points[index]],.mint,1.5)
                        if let pivot = link.pivot, pivot > 0, pivot <= points.count {
                            line([points[pivot-1],points[index]],.mint.opacity(0.65),1)
                        }
                    }
                    line(path,.cyan,2.5)
                    if let bend = (try? resolved.schedule())?.legs.first(where:{ $0.toStation == index+1 })?.bend {
                        line([bend.start,bend.center,bend.end],.orange.opacity(0.85),1.5)
                        ctx.draw(Text(String(format:"R %.2f",bend.radiusMM)).font(.caption.bold()).foregroundColor(.orange),
                                 at:xy(bend.center),anchor:.topLeading)
                    }
                    if let rule {
                        let nodes = rule.stations.compactMap { i in points.indices.contains(i-1) ? xy(points[i-1]) : nil }
                        if nodes.count >= 2 {
                            var guide = Path()
                            if nodes.count == 4 && rule.kind != .coplanar {
                                guide.addLines(Array(nodes.prefix(2)))
                                guide.move(to:nodes[2]);guide.addLine(to:nodes[3])
                            } else { guide.addLines(nodes) }
                            ctx.stroke(guide,with:.color(.mint),style:StrokeStyle(lineWidth:2,dash:[5,3]))
                        }
                        let value = rule.value.map { String(format:"  %.2f%@",$0,rule.kind == .angle ? "°" : " mm") } ?? ""
                        let name = rule.displayName
                        let caption = Text(name+value).font(.caption.bold()).foregroundColor(.mint)
                        ctx.draw(caption,at:CGPoint(x:w/2,y:52))
                    }
                    drawStations(&ctx,at:points.map(xy))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { event in
                    let dx=event.translation.width,dy=event.translation.height
                    if drag==nil && orbit==nil {
                        if let hit = SpatialStationHit(points.map(xy),at:event.startLocation,selected:index) {
                            nextOnClick = hit.clicked
                            index = hit.pressed
                            drag=(points[hit.pressed],scale,center)
                        } else { orbit=[yaw,pitch] }
                    }
                    if let orbit {
                        yaw=orbit.x+dx*0.009;pitch=min(1.52,max(-1.52,orbit.y+dy*0.009))
                    } else if let drag, abs(dx)+abs(dy)>1 {
                        nextOnClick = nil
                        let a=plane==2 ? 1:0,b=plane==0 ? 1:2
                        let det=u[a]*v[b]-v[a]*u[b]
                        guard abs(det)>0.03 else { return }
                        var point=drag.point
                        point[a]+=(dx*v[b]+dy*u[b])/(det*drag.scale)
                        point[b]+=(-dy*u[a]-dx*v[a])/(det*drag.scale)
                        if snap {
                            point[a] = (point[a]/pitchMM).rounded()*pitchMM
                            point[b] = (point[b]/pitchMM).rounded()*pitchMM
                        }
                        if sketch.constraints?.isEmpty == false {
                            do {
                                var moved = resolved
                                try moved.drag(station:index+1,to:point)
                                sketch = moved
                                error = ""
                            } catch { self.error = error.localizedDescription }
                        } else if sketch.stations[index].link != nil {
                            sketch.stations[index].point += point - points[index]
                        } else { sketch.stations[index].point=point }
                    }
                }.onEnded { _ in
                    if let nextOnClick, sketch.stations.indices.contains(nextOnClick) { index = nextOnClick }
                    nextOnClick=nil;drag=nil;orbit=nil
                })
                VStack {
                    Picker("Drag plane",selection:$plane) {
                        Text("XY").tag(0);Text("XZ").tag(1);Text("YZ").tag(2)
                    }.pickerStyle(.segmented).frame(width:235)
                    Spacer()
                    HStack {
                        Toggle("Snap",isOn:$snap)
                        Picker("Grid",selection:$pitchMM) {
                            ForEach([0.1,0.5,1,2,5,10,25],id:\.self) { step in
                                Text(String(format:"%g mm",step)).tag(step)
                            }
                        }.labelsHidden().frame(width:90).disabled(!snap)
                        Button("Face plane") {
                            yaw = plane == 2 ? .pi/2 : 0
                            pitch = plane == 0 ? .pi/2 : 0
                        }
                        Button("Isometric") { yaw = 0.7854; pitch = 0.61548 }
                    }.controlSize(.small)
                    Text("Drag a point on the plane or drag the background to orbit.").font(.caption)
                }.padding(12).environment(\.colorScheme,.dark).foregroundStyle(.white)
            }.clipShape(RoundedRectangle(cornerRadius:12))
        }
    }
}

extension MacCadMCP {
    private static let sectionOffset: Object = ["type":"array","items":number,"minItems":2,"maxItems":2]
    static let spatialLoftTool = tool("spatial_loft", """
    Create a sweep with one open 3D sketch ID in sources, or use profile sketch with a second closed linear profile.
    Circle or pipe width is diameter. Pipe follows a straight-leg sketch with bendRadius at every turn, including closed loops.
    Rectangle and pipe/circle support wall. Ellipse width is major diameter. Polygon vertices are [x,y] mm.
    Hold a projected up vector with fixedUp or follow the transported frame. Controls interpolate scale and absolute
    noncircular twistDegrees at increasing interior path fractions, from 1/0 to endScale/twistDegrees.
    Override heightScale separately from scale, and offset [x,y] mm in the twisted frame. Use endHeightScale
    and endOffset for the final section, clearEndHeight:true to relink. Ease blends scale, offset, twist with smoothstep.
    For sections, list 2–12 closed linear 3D sketches, then up to eight smooth rails. Each rail passes through a distinct
    corresponding corner of every loop. Without guides, matchCorners can align seams and split edges of unequal sections.
    Set cubic:true for exact Hermite rail edges and C1 cubic spans. Without rails optionally use startNormal and
    endNormal (0 automatic, positive up to 3 for weighted section normals). Disable ruled for cubic.
    Supply featureID alone with revision to inspect. Patch fields on an existing feature, or change profile to reset
    its dimensions. Use controls:[] or clearUp:true to clear. Preview leaves history unchanged.
    """, ["revision":integer,"name":string,"featureID":string,"preview":boolean,
          "profile":choice(SpatialLoft.Profile.allCases.map(\.rawValue)),
          "sources":["type":"array","minItems":1,"maxItems":20,"items":string] as Object,
          "width":number,"height":number,"wall":number,"twistDegrees":number,"endScale":number,"up":spatialPoint,
          "polygon":["type":"array","items":["type":"array","items":number,"minItems":2,"maxItems":2] as Object] as Object,
          "endHeightScale":number,"clearEndHeight":boolean,"endOffset":sectionOffset,"ease":boolean,
          "fixedUp":boolean,"clearUp":boolean,"matchCorners":boolean,"controls":["type":"array","maxItems":12,
            "items":modelingObject(["fraction":number,"scale":number,"twistDegrees":number,"heightScale":number,"offset":sectionOffset],
                                   requiring:["fraction","scale","twistDegrees"])] as Object,
          "cubic":boolean,"startNormal":number,"endNormal":number,
          "ruled":boolean,"railCount":integer],requiring:["revision"])

    func spatialLoft(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let id: CADID? = try args.optional("featureID")
        var previous: SpatialLoft?, earlier = [CADID]()
        if let id {
            guard let f = doc.part.package.manifest.features.first(where:{ $0.id == id }),
                  f.enabled, case .spatial(.loft(let design)) = f.parameters else {
                throw MCPFailure("Choose an enabled spatial sweep or loft.")
            }
            previous = design
            earlier = f.inputs.compactMap(\.producer)
        }
        guard let profile: SpatialLoft.Profile = try args.optional("profile") ?? previous?.profile else {
            throw MCPFailure("Supply a sweep or loft profile.")
        }
        let old = previous?.profile == profile ? previous : nil
        let clear = try args.optional("clearUp") ?? false
        guard !clear || (args.values["up"] == nil && args.values["fixedUp"] == nil) else {
            throw MCPFailure("Clear the axis or set a new one.")
        }
        let clearHeight: Bool = try args.optional("clearEndHeight") ?? false
        guard !clearHeight || args.values["endHeightScale"] == nil else { throw MCPFailure("Clear or set the final height scale.") }
        let cubic: Bool? = try args.optional("cubic") ?? old?.cubic
        let p = try SpatialLoft(profile:profile,width:args.optional("width") ?? old?.width ?? 8,
                                height:args.optional("height") ?? old?.height ?? 4,endScale:args.optional("endScale") ?? old?.endScale ?? 1,
                                twist:args.optional("twistDegrees") ?? old?.twist ?? 0,up:clear ? nil : args.optional("up") ?? old?.up,
                                polygon:args.optional("polygon") ?? old?.polygon,wall:args.optional("wall") ?? old?.wall ?? 0,
                                ruled:args.optional("ruled") ?? old?.ruled ?? false,railCount:args.optional("railCount") ?? old?.railCount ?? 0,
                                controls:args.optional("controls") ?? old?.controls,fixedUp:clear ? nil : args.optional("fixedUp") ?? old?.fixedUp,
                                matchCorners:args.optional("matchCorners") ?? old?.matchCorners,cubic:cubic,
                                startNormal:args.optional("startNormal") ?? (cubic == true ? old?.startNormal : nil),
                                endNormal:args.optional("endNormal") ?? (cubic == true ? old?.endNormal : nil),
                                endHeightScale:clearHeight ? nil : args.optional("endHeightScale") ?? old?.endHeightScale,
                                endOffset:args.optional("endOffset") ?? old?.endOffset,ease:args.optional("ease") ?? old?.ease)
        let sources: [CADID] = try args.optional("sources") ?? earlier
        let edit = try SpatialEdit(.loft(p),sources:sources,editing:id,name:args.optional("name"))
        let preview = try args.optional("preview") ?? false
        let inspect = id != nil && args.values.keys.allSatisfy { ["featureID","document","revision","preview"].contains($0) }
        let result = inspect ? doc.part : try await edit.apply(doc, revision:args.required("revision"),preview:preview)
        guard let body = result.versions.first(where:{$0.key.featureId == edit.id})?.value else { throw MCPFailure("No solid was generated.") }
        var design = try json(p) as? Object ?? [:]
        design["twistDegrees"] = design.removeValue(forKey:"twist")
        return ["featureID":edit.id.description,"bodyID":body.id.description,"volumeMM3":body.scene.properties.volume,
                "design":design,"sources":sources.map(\.description),"revision":doc.part.package.manifest.revision,"preview":preview]
    }

}

extension SceneDocument {
    func beginSpatialLoft() {
        let first = part.package.manifest.features.first { if case .spatial(.path) = $0.parameters { return $0.enabled }; return false }
        let chosen = selectedRecord.flatMap { f -> Feature? in if case .spatial(.path) = f.parameters { return f };return nil }
        let sources = (chosen ?? first).map { [$0.id] } ?? []
        var loft = SpatialLoft()
        if case .spatial(.path(let path)) = (chosen ?? first)?.parameters, path.hasBends { loft.profile = .pipe }
        spatialEditor = SpatialEdit(.loft(loft),sources:sources)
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
                            if profile == .sketch, let loop = options.first(where:{ f in
                                if case .spatial(.path(let path)) = f.parameters { return path.closed && !ids.contains(f.id) }
                                return false
                            }) { ids.append(loop.id) }
                            if profile == .polygon { p.polygon = [[-5,-3],[5,-3],[0,4]] }
                        }
                        ForEach(ids.indices,id:\.self) { i in
                            HStack {
                                Picker(sourceLabel(i),selection:Binding(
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
                                .disabled(ids.count>=min(options.count,20))
                            Stepper("Trailing rails   \(p.railCount)",value:$p.railCount,in:0...8)
                                .onChange(of:p.railCount) { _, count in if count > 0 { p.ruled = false; p.matchCorners = nil; p.startNormal = nil; p.endNormal = nil } }
                            if p.railCount == 0 {
                                Toggle("Match corners",isOn:Binding(get:{p.matchCorners == true},set:{p.matchCorners=$0}))
                                Text("Align seams and split edges when counts differ.").font(.caption)
                            }
                            Toggle("Cubic spans",isOn:Binding(get:{p.cubic == true},set:{
                                p.cubic = $0
                                if $0 { p.ruled = false } else { p.startNormal = nil; p.endNormal = nil }
                            }))
                            if p.cubic == true {
                                if p.railCount == 0 {
                                    field("Start normal",Binding(get:{p.startNormal ?? 0},set:{p.startNormal=$0}))
                                    field("End normal",Binding(get:{p.endNormal ?? 0},set:{p.endNormal=$0}))
                                    Text("Use 0 for automatic handles. A weight of 1 follows the section normal for one projected span.").font(.caption)
                                } else {
                                    Text("Rail handles set the exact edge tangents.").font(.caption)
                                }
                            }
                            Text("Choose closed, straight-sided loops. Add smooth guide paths last.").font(.caption)
                        } else {
                            sweepFields
                        }
                        if p.profile != .pipe { Toggle("Ruled between stations",isOn:$p.ruled).disabled(p.railCount>0 || p.cubic == true) }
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
        if p.profile == .pipe {
            field("Outside diameter",$p.width)
            field("Wall (0 for solid)",$p.wall)
            Text("Use a straight-leg route with a bend radius at every turn. Closed routes are supported.").font(.caption)
            if let feature = options.first(where:{$0.id == ids.first}), case .spatial(.path(let route)) = feature.parameters {
                if let schedule = try? route.pipeSchedule(diameter:p.width) {
                    Text(String(format:"Centerline   %.3f mm",schedule.lengthMM)).font(.headline.monospacedDigit())
                }
            }
        } else { sweepDimensions }
    }

    @ViewBuilder private var sweepDimensions: some View {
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
        } else if p.profile == .sketch {
            Text("Use an open path and a closed linear 3D sketch. The first profile edge sets local X. The vertex mean sits on the path.").font(.caption)
            if ids.count == 1 {
                Button("Add profile") { if let f = options.first(where:{!ids.contains($0.id)}) { ids.append(f.id) } }
            }
        } else {
            field(p.profile == .circle ? "Diameter" : "Width",$p.width)
            if p.profile != .circle { field("Height",$p.height) }
            if p.profile != .ellipse { field("Wall (0 for solid)",$p.wall) }
        }
        field("End scale",$p.endScale)
        if p.profile != .circle { field("Twist °",$p.twist) }
        Toggle("Ease between sections",isOn:Binding(get:{p.ease == true},set:{p.ease = $0}))
        controls
        DisclosureGroup("Section height and offset") {
            Text("Offsets follow local X and Y after twisting. Height follows Scale unless overridden.").font(.caption)
            ForEach(0..<(p.controls?.count ?? 0),id:\.self) { i in
                Text("Section \(i+1)").font(.headline)
                placement(i)
            }
            Text("End").font(.headline)
            placement(nil)
        }
        Toggle("Set start axis",isOn:Binding(get:{p.up != nil},set:{
            p.up = $0 ? [0,0,1]:nil
            if !$0 { p.fixedUp = nil }
        }))
        if p.up != nil {
            Toggle("Hold axis along path",isOn:Binding(get:{p.fixedUp == true},set:{p.fixedUp=$0}))
            HStack {
                ForEach(0..<3,id:\.self) { i in
                    TextField(["X","Y","Z"][i],value:Binding(get:{p.up?[i] ?? 0},set:{p.up?[i]=$0}),format:.number)
                }
            }
        }
    }
    @ViewBuilder private func placement(_ i:Int?) -> some View {
        let height = Binding<Double?>(get:{
            guard let i else { return p.endHeightScale }
            return p.controls?.indices.contains(i) == true ? p.controls?[i].heightScale : nil
        },set:{ value in
            guard let i else { p.endHeightScale = value; return }
            if p.controls?.indices.contains(i) == true { p.controls?[i].heightScale = value }
        })
        let offset = Binding<SIMD2<Double>?>(get:{
            guard let i else { return p.endOffset }
            return p.controls?.indices.contains(i) == true ? p.controls?[i].offset : nil
        },set:{ value in
            guard let i else { p.endOffset = value; return }
            if p.controls?.indices.contains(i) == true { p.controls?[i].offset = value }
        })
        if p.profile != .circle {
            HStack {
                Toggle("Independent height",isOn:Binding(get:{height.wrappedValue != nil},set:{ on in
                    let scale = i.map { controlValue($0,\.scale).wrappedValue } ?? p.endScale
                    height.wrappedValue = on ? scale : nil
                }))
                if height.wrappedValue != nil {
                    TextField("Scale",value:Binding(get:{height.wrappedValue ?? 1},set:{ height.wrappedValue=$0 }),format:.number)
                        .frame(width:76).accessibilityLabel("Height scale")
                }
            }
        }
        HStack {
            Text("Offset mm")
            ForEach(0..<2,id:\.self) { axis in
                Text(axis == 0 ? "X" : "Y").foregroundStyle(.secondary)
                TextField("mm",value:Binding(get:{offset.wrappedValue?[axis] ?? 0},set:{ value in
                    var v = offset.wrappedValue ?? .zero
                    v[axis] = value
                    offset.wrappedValue = v == .zero ? nil : v
                }),format:.number)
            }
        }
    }

    private func sourceLabel(_ i:Int) -> String {
        if p.profile == .sketch { return i == 0 ? "Path" : "Profile" }
        if p.profile != .sections { return "Path" }
        return i < ids.count-p.railCount ? "Section \(i+1)" : "Rail \(i+1-ids.count+p.railCount)"
    }

    private func controlValue(_ index:Int, _ key:WritableKeyPath<SpatialLoft.Control,Double>) -> Binding<Double> {
        Binding(get:{
            guard let controls = p.controls, controls.indices.contains(index) else { return 0 }
            return controls[index][keyPath:key]
        },set:{ value in
            if p.controls?.indices.contains(index) == true { p.controls?[index][keyPath:key] = value }
        })
    }

    @ViewBuilder private var controls: some View {
        let list = p.controls ?? []
        Divider()
        HStack {
            Text("Intermediate sections").font(.headline)
            Spacer()
            Button {
                var track = list
                let start = SpatialLoft.Control(fraction:0,scale:1)
                let end = SpatialLoft.Control(fraction:1,scale:p.endScale,twistDegrees:p.twist,heightScale:p.endHeightScale,offset:p.endOffset)
                let stops = [start]+list+[end]
                let gaps = zip(stops,stops.dropFirst()).map { $1.fraction-$0.fraction }
                if let largest = gaps.max(), let i = gaps.firstIndex(of:largest) {
                    let a = stops[i], b = stops[i+1]
                    let h = ((a.heightScale ?? a.scale)+(b.heightScale ?? b.scale))/2
                    let offset = ((a.offset ?? .zero)+(b.offset ?? .zero))/2
                    track.insert(.init(fraction:(a.fraction+b.fraction)/2,scale:(a.scale+b.scale)/2,
                                       twistDegrees:(a.twistDegrees+b.twistDegrees)/2,
                                       heightScale:a.heightScale == nil && b.heightScale == nil ? nil : h,
                                       offset:offset == .zero ? nil : offset),at:i)
                    p.controls = track
                }
            } label:{Image(systemName:"plus")}.disabled(list.count>=12).help("Add a section in the longest interval")
        }
        if !list.isEmpty {
            Grid(horizontalSpacing:6) {
                GridRow {
                    Text("Fraction"); Text("Scale")
                    if p.profile != .circle { Text("Twist °") }
                }.font(.caption)
                ForEach(list.indices,id:\.self) { i in
                    GridRow {
                        TextField("Fraction",value:controlValue(i,\.fraction),format:.number)
                        TextField("Scale",value:controlValue(i,\.scale),format:.number)
                        if p.profile != .circle {
                            TextField("Turn",value:controlValue(i,\.twistDegrees),format:.number)
                        }
                        Button("−") { if p.controls?.indices.contains(i) == true { p.controls?.remove(at:i) } }
                    }
                }
            }
            Text("Use fractions between 0 and 1 in ascending order.").font(.caption)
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
