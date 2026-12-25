import MacCadCore
import MacCadSketch
import SwiftUI
import simd

private extension SpatialSketch {
    /// Releasing a dimension should leave the geometry where the user saw it.
    /// Construction points store offsets, so keep those relative to their anchors.
    mutating func retainPose(_ points: [Point]) {
        for i in stations.indices where stations[i].link == nil { stations[i].point = points[i] }
    }
}

private extension SpatialFeature {
    func isCompatible(with replacement: Self) -> Bool {
        switch (self, replacement) { case (.path, .path), (.loft, .loft), (.gusset, .gusset), (.rolled, .rolled): true; default: false }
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
        self.id = id ?? CADID(); self.value = value; self.sources = sources; self.editing = id != nil; self.name = name
    }

    static func existing(_ f: Feature) -> Self? {
        guard f.enabled, case .spatial(let value) = f.parameters else { return nil }
        if case .surface = value { return nil }
        var edit = Self(value, sources: f.inputs.compactMap(\.producer), editing: f.id)
        edit.expressions = f.expressions
        return edit
    }

    /// Only a new feature defaults to the latest sketch. An edit whose sketch is unavailable needs a deliberate choice.
    func initialSource(in paths: [Feature]) -> CADID? {
        paths.first { $0.id == sources.first }?.id ?? (editing ? nil : paths.last?.id)
    }

    /// Master station numbers are external references, unlike constraints local to a route.
    static func checkNumbering(_ id: CADID, firstChanged: Int, expressions: [FeatureExpression], in manifest: PartManifest) throws {
        let driven = expressions.contains { if case .stationCoordinate(let n, _) = $0.field { return n >= firstChanged }; return false }
        let used = manifest.features.contains { f in
            guard f.inputs.contains(.featureSource(id)) else { return false }
            if case .spatial(.rolled(let r)) = f.parameters { return max(r.from,r.to) >= firstChanged }
            if case .spatial(.gusset(let g)) = f.parameters { return g.references.contains { $0 >= firstChanged } }
            if case .spatial(.member(let m)) = f.parameters { return m.references.contains { $0 >= firstChanged } }
            if case .spatial(.path(let p)) = f.parameters { return p.constraints?.contains { $0.pin?.source == id && ($0.pin?.station ?? 0) >= firstChanged } == true }
            return false
        }
        guard !used && !driven else {
            throw SketchError.invalid("This would renumber a referenced station. Append at the end or detach the affected links first.")
        }
    }

    @MainActor func apply(_ document: SceneDocument, revision: UInt64, preview: Bool) async throws -> PartEvaluation {
        guard document.canStartFeature, !document.isExporting else { throw MCPFailure("Finish the active edit first.") }
        var package = document.part.package, sources = self.sources
        if case .path(let path) = value { sources = path.pinSources }
        let inputs = sources.map(FeatureInput.featureSource)
        if editing {
            guard let index = package.manifest.features.firstIndex(where: { $0.id == id }),
                  let old = Self.existing(package.manifest.features[index]), old.value.isCompatible(with: value),
                  package.manifest.features[index].enabled else { throw MCPFailure("Select an enabled \(value.title) to edit.") }
            switch value {
            case .path, .rolled: package.manifest.features[index].expressions = expressions
            default: break
            }
            package.manifest.features[index].parameters = .spatial(value)
            package.manifest.features[index].inputs = inputs
            if let name { package.manifest.features[index].name = name }
        } else {
            let owner = sources.first.flatMap { source in package.manifest.features.first { $0.id == source }?.componentID }
            var feature = Feature(.spatial(value), inputs: inputs, name: name, id: id, componentID: sources.isEmpty ? document.activeComponentID : owner)
            feature.expressions = expressions; package.manifest.features.append(feature)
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
        case .fixed: "Fix position"; case .fixX: "Fix X"; case .fixY: "Fix Y"; case .fixZ: "Fix Z"
        case .deltaX: "X distance"; case .deltaY: "Y distance"; case .deltaZ: "Z distance"
        case .equalLength: "Equal length"; case .pointOnLine: "Point on line"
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
    var displayName: String { pin?.station != nil ? "Skeleton pin" : (pin == nil ? kind.title : "Surface pin") }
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
        VStack(alignment: .leading, spacing: 10) {
            if let solution {
                HStack {
                    Image(systemName: solution.degreesOfFreedom == 0 ? "lock.fill" : "move.3d")
                    Text(solution.degreesOfFreedom == 0 ? "Fully constrained"
                         : solution.degreesOfFreedom == 1 ? "1 degree of freedom" : "\(solution.degreesOfFreedom) degrees of freedom")
                        .font(.headline.monospacedDigit())
                }.foregroundStyle(solution.degreesOfFreedom == 0 ? Color.mint : Color.primary)
                let mobility = solution.mobility[index]
                Text("Station \(index + 1) · " + (mobility == 0 ? "Fixed" : "\(mobility) free direction\(mobility == 1 ? "" : "s")"))
                    .font(.callout).foregroundStyle(.secondary)
                if !solution.redundant.isEmpty {
                    Label("Redundant " + solution.redundant.map { "#\($0)" }.joined(separator: ", "),
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            } else {
                Label("Check constraints", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            HStack {
                CasePicker("New constraint", selection: $next) { kind in
                    Text(kind.title).disabled(minimumStations(kind) > draft.stations.count)
                }.labelsHidden()
                Button("Add") { append(next) }
                    .disabled(rules.count >= 128 || minimumStations(next) > draft.stations.count)
            }
            if let i = highlighted, rules.indices.contains(i) {
                fields(i, rules[i]).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
            }
            if rules.isEmpty {
                Text("Select a point on the model. Add a constraint, then choose the numbered stations it relates.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Constraints · \(rules.count)").font(.headline)
                ForEach(rules.indices, id: \.self) { i in
                    let rule = rules[i]
                    Button {
                        highlighted = i
                        if let station = rule.stations.first { index = station - 1 }
                    } label: {
                        HStack(spacing: 6) {
                            Text("#\(i + 1)").monospacedDigit().foregroundStyle(.secondary)
                            Text(rule.displayName)
                            Spacer()
                            Text(rule.stations.map(String.init).joined(separator: " · ")).font(.caption.monospacedDigit())
                            if solution?.redundant.contains(i + 1) == true {
                                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                            }
                        }.padding(6).contentShape(Rectangle())
                         .background(highlighted == i ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func minimumStations(_ kind: Kind) -> Int { kind.stationCount == 4 && kind != .coplanar ? 3 : kind.stationCount }

    private func append(_ kind: Kind) {
        let n = draft.stations.count
        let order = (0..<4).map { (index + $0) % n + 1 }
        let ids = kind.stationCount == 4 && kind != .coplanar
            ? [order[0], order[1], order[1], order[2]] : Array(order.prefix(kind.stationCount))
        let points = solution?.points ?? draft.stations.map(\.point)
        let p = points[index], d = points[order[1] - 1] - p
        var rule = Rule(kind, stations: ids)
        switch kind {
        case .fixed: rule.point = p
        case .fixX: rule.value = p.x; case .fixY: rule.value = p.y; case .fixZ: rule.value = p.z
        case .deltaX: rule.value = d.x; case .deltaY: rule.value = d.y; case .deltaZ: rule.value = d.z
        case .distance: rule.value = simd_length(d)
        case .angle: rule.value = 90
        default: break
        }
        highlighted = rules.count
        draft.constraints = rules + [rule]
    }

    private func update(_ i: Int, _ change: (inout Rule) -> Void) {
        guard var all = draft.constraints, all.indices.contains(i) else { return }
        change(&all[i])
        if let pin = all[i].pin, let source = sources.first(where: { $0.id == pin.source }),
           case .spatial(.surface(let surface)) = source.parameters,
           let sample = try? surface.probe(atU: pin.u, atV: pin.v) {
            all[i].point = sample.positionMM + sample.normal * pin.offset
        }
        draft.constraints = all
    }

    private func tripleFields(_ i: Int, labels: [String], placeholder: String, values: [Double],
                              caption: Bool = true, set: @escaping (inout Rule, Int, Double) -> Void) -> some View {
        HStack {
            ForEach(0..<3, id: \.self) { j in
                let field = TextField(caption ? placeholder : labels[j],
                                      value: Binding(get: { values[j] }, set: { v in update(i) { set(&$0, j, v) } }),
                                      format: .number)
                if caption { VStack(alignment: .leading) { Text(labels[j]).font(.caption); field } } else { field }
            }
        }
    }

    private func fields(_ i: Int, _ rule: Rule) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("#\(i + 1)  \(rule.kind.title)").font(.headline)
                Spacer()
                Button(role: .destructive) {
                    var copy = rules
                    guard copy.indices.contains(i) else { return }
                    copy.remove(at: i)
                    highlighted = copy.isEmpty ? nil : min(i, copy.count - 1)
                    if let solution { draft.retainPose(solution.points) }
                    draft.constraints = copy.isEmpty ? nil : copy
                } label: { Image(systemName: "trash") }.help("Remove this constraint")
            }
            Text(rule.kind.guide).font(.caption)
            Grid(alignment: .leading, horizontalSpacing: 6) {
                ForEach(0..<((rule.stations.count + 1) / 2), id: \.self) { row in
                    GridRow {
                        ForEach(0..<2, id: \.self) { col in
                            let j = row * 2 + col
                            if rule.stations.indices.contains(j) {
                                Picker(["A", "B", "C", "D"][j], selection: Binding(get: { rule.stations[j] }, set: { number in
                                    update(i) { if $0.stations.indices.contains(j) { $0.stations[j] = number } }
                                    index = number - 1
                                })) {
                                    ForEach(1...draft.stations.count, id: \.self) { Text("\($0)").tag($0) }
                                }
                            }
                        }
                    }
                }
            }
            if let value = rule.value {
                LabeledContent(rule.kind == .angle ? "Degrees" : "Value · mm") {
                    TextField("Value", value: Binding(get: { value }, set: { v in update(i) { $0.value = v } }), format: .number)
                }
            }
            if rule.kind == .fixed { fixed(i, rule) }
        }
    }

    @ViewBuilder private func fixed(_ i: Int, _ rule: Rule) -> some View {
        if !sources.isEmpty {
            Picker("Target", selection: Binding(get: { rule.pin?.source }, set: { id in
                update(i) { item in item.pin = id.map { source in
                    if case .spatial(.path)? = sources.first(where: { $0.id == source })?.parameters {
                        return SpatialSketch.Pin(source: source, station: 1)
                    }
                    return SpatialSketch.Pin(source: source, u: 0.5, v: 0.5)
                } }
            })) {
                Text("Coordinates").tag(CADID?.none)
                ForEach(sources, id: \.id) { Text("\($0.name) · \($0.id.description.prefix(6))").tag(Optional($0.id)) }
            }
        }
        if let pin = rule.pin, let station = pin.station,
           case .spatial(.path(let master))? = sources.first(where: { $0.id == pin.source })?.parameters {
            Picker("Master station", selection: Binding(get: { station }, set: { n in update(i) { $0.pin?.station = n } })) {
                ForEach(master.stations.indices, id: \.self) { j in Text("\(j + 1)").tag(j + 1) }
            }
            Text("Offset from master · mm").font(.caption)
            tripleFields(i, labels: ["X", "Y", "Z"], placeholder: "", values: (0..<3).map { pin.translation?[$0] ?? 0 },
                         caption: false) { $0.pin?.translation?[$1] = $2 }
        } else if let pin = rule.pin {
            let keys: [WritableKeyPath<SpatialSketch.Pin, Double>] = [\.u, \.v, \.offset]
            tripleFields(i, labels: ["U", "V", "Offset mm"], placeholder: "Value", values: keys.map { pin[keyPath: $0] }) {
                $0.pin?[keyPath: keys[$1]] = $2
            }
        } else {
            tripleFields(i, labels: ["X", "Y", "Z"], placeholder: "mm", values: (0..<3).map { rule.point?[$0] ?? 0 }) {
                $0.point?[$1] = $2
            }
        }
    }
}

private final class SpatialSolveCache {
    struct Entry {
        let geometry: Result<SpatialSketch, Error>
        let check: Result<SpatialSketch.Solution, Error>
        let samples: Result<[SIMD3<Double>], Error>
        let schedule: SpatialSketch.BendSchedule?
    }
    private var key: (draft: SpatialSketch, coordinates: [SkeletonCoordinate], evaluationID: UUID)?
    private var entry: Entry?

    func evaluate(draft: SpatialSketch, coordinates: [SkeletonCoordinate],
                  expressions: [FeatureExpression], part: PartEvaluation, owner: CADID?) -> Entry {
        if let key, let entry, key.draft == draft, key.coordinates == coordinates, key.evaluationID == part.evaluationID {
            return entry
        }
        let geometry = Result<SpatialSketch, Error> {
            var path = draft
            _ = try SkeletonCoordinate.resolve(coordinates, on: &path, existing: expressions, in: part.package.manifest)
            return try path.resolvingPins(in: part, owner: owner)
        }
        let check = Result<SpatialSketch.Solution, Error> { try geometry.get().solve() }
        let samples = Result<[SIMD3<Double>], Error> { try geometry.get().samples(subdivisions: 32) }
        let schedule: SpatialSketch.BendSchedule? = draft.smooth ? nil : (try? geometry.get().schedule())
        let built = Entry(geometry: geometry, check: check, samples: samples, schedule: schedule)
        key = (draft, coordinates, part.evaluationID)
        entry = built
        return built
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
    @State private var task: Task<Void, Never>?
    @State private var solveCache = SpatialSolveCache()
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

    private var cachedSolve: SpatialSolveCache.Entry {
        solveCache.evaluate(draft: draft, coordinates: coordinates, expressions: edit.expressions, part: document.part, owner: owner)
    }

    var body: some View {
        let solved = cachedSolve
        let solution = try? solved.check.get()
        return VStack(alignment:.leading,spacing:16) {
            Label("3D Sketch", systemImage:"point.3.connected.trianglepath.dotted").font(.title2.bold())
            HStack(alignment:.top,spacing:18) {
                SpatialCanvas(sketch:$draft,index:$index,error:$error,solution:solution,rule:selection,
                              resolved:(try? solved.geometry.get()) ?? draft,
                              cachedPath:(try? solved.samples.get()),
                              cachedSchedule:solved.schedule)
                    .frame(minWidth:425,minHeight:360)
                VStack(alignment:.leading) {
                    Picker("Edit",selection:$constraints) {
                        Text("Stations").tag(false)
                        Text("Constraints").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                    if case .failure(let issue) = solved.check {
                        Text(issue.localizedDescription).font(.callout).foregroundStyle(.orange)
                            .lineLimit(4).help(issue.localizedDescription)
                    }
                    ScrollView {
                        if constraints {
                            SpatialRules(draft:$draft,index:$index,highlighted:$highlighted,
                                         solution:solution,sources:surfaces).padding(.trailing,6)
                        } else { inspector(solved).padding(.trailing,6) }
                    }
                }.frame(width:275)
            }.disabled(working)
            if !error.isEmpty { Text(error).foregroundStyle(.red).lineLimit(3).help(error) }
            HStack {
                Toggle("Smooth", isOn:Binding(get:{draft.smooth},set:{ new in
                    draft.smooth = new
                    for i in draft.stations.indices {
                        if new { draft.stations[i].bendRadius = nil }
                        else { draft.stations[i].tangent = nil }
                    }
                })).disabled(working)
                Toggle("Close loop",isOn:$draft.closed)
                    .onChange(of:draft.closed) { _, closed in
                        if !closed {
                            draft.stations[0].bendRadius = nil
                            draft.stations[draft.stations.count-1].bendRadius = nil
                        }
                    }.disabled(working)
                Spacer()
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply",action:apply).keyboardShortcut(.defaultAction).disabled(working || solution == nil)
            }
        }.padding(20).frame(width:800,height:560)
        .onDisappear { task?.cancel() }
        .onChange(of:draft) { _,_ in error = "" }
        .onChange(of:constraints) { _, open in
            if open, highlighted == nil, draft.constraints?.isEmpty == false { highlighted = 0 }
        }
    }
    private func inspector(_ solved: SpatialSolveCache.Entry) -> some View {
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
            vector($draft.stations[index].point)
            SkeletonCoordinateFields(coordinates: $coordinates, number: index + 1).id(index)
            if index > 0, draft.stations[index].link == nil { incoming }
            if !draft.smooth, canBend { bendControls }
            if draft.smooth {
                Toggle("Set tangent", isOn: .toggle($draft.stations[index].tangent, default: [15, 0, 0]))
                if draft.stations[index].tangent != nil { vector(.optional($draft.stations[index].tangent, default: .zero)) }
            }
            if let points = try? solved.check.get().points, points.indices.contains(index) {
                let p = points[index]
                Text(String(format: "Solved   %.2f   %.2f   %.2f", p.x, p.y, p.z)).font(.caption.monospacedDigit())
            }
            if !draft.smooth, let route = solved.schedule { scheduleView(route) }
            if (try? solved.check.get()) != nil, case .failure(let issue) = solved.samples {
                Text(issue.localizedDescription).font(.callout).foregroundStyle(.orange)
            }
        }.textFieldStyle(.roundedBorder)
    }
    private var canBend: Bool { draft.closed || (index > 0 && index + 1 < draft.stations.count) }

    private func changeStation(inserting: Bool) {
        do {
            let points = (try? resolved().solved()) ?? draft.stations.map(\.point), p = points[index]
            let next = index + 1 < points.count ? points[index + 1] : p + [20, 20, 0]
            let n = index + (inserting ? 2 : 1)
            if coordinates.contains(where: { $0.station >= n }) {
                throw SketchError.invalid("Clear the affected driving expressions before renumbering stations.")
            }
            try SpatialEdit.checkNumbering(edit.id, firstChanged: n, expressions: [], in: document.part.package.manifest)
            try draft.changeStation(at: index + (inserting ? 1 : 0), inserting: inserting ? .init((p + next) / 2) : nil)
            index = inserting ? index + 1 : max(0, index - 1); error = ""
        } catch { self.error = error.localizedDescription }
    }

    private var construction: some View {
        let link = draft.stations[index].link
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Position", selection: Binding(get: { draft.stations.indices.contains(index) ? draft.stations[index].link?.kind : nil }, set: { place($0) })) {
                Text("Coordinates").tag(SpatialSketch.Link.Kind?.none)
                ForEach(SpatialSketch.Link.Kind.allCases, id: \.self) { kind in
                    if index > 1 || kind != .between { Text(kind.rawValue.capitalized).tag(Optional(kind)) }
                }
            }
            if let link {
                Picker("Source", selection: linkField(\.source, link.source)) {
                    ForEach(1...max(index, 1), id: \.self) { Text("Station \($0)").tag($0) }
                }
                if link.kind != .offset {
                    Picker(link.kind == .between ? "Toward" : "Through", selection: linkField(\.pivot, link.pivot)) {
                        if link.kind != .between { Text("Origin").tag(Int?.none) }
                        ForEach(1...max(index, 1), id: \.self) { Text("Station \($0)").tag(Optional($0)) }
                    }
                }
                if let axis = link.axis {
                    Picker(link.kind == .rotate ? "Axis" : "Plane normal", selection: linkField(\.axis, axis)) {
                        ForEach(SpatialSketch.Link.Axis.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag(Optional($0)) }
                    }.pickerStyle(.segmented)
                }
                if link.kind == .rotate {
                    LabeledContent("Rotation °") { TextField("Degrees", value: linkField(\.degrees, link.degrees), format: .number) }
                }
                if link.kind == .between {
                    LabeledContent("Fraction") { TextField("0–1", value: linkField(\.fraction, link.fraction), format: .number) }
                }
                Button("Zero offset") { draft.stations[index].point = .zero }
            }
        }
    }
    private func linkField<T>(_ key: WritableKeyPath<SpatialSketch.Link, T>, _ fallback: T) -> Binding<T> {
        .map($draft.stations[index].link, get: { $0?[keyPath: key] ?? fallback }, set: { $0?[keyPath: key] = $1 })
    }
    private func place(_ kind: SpatialSketch.Link.Kind?) {
        guard index > 0, draft.stations.indices.contains(index) else { return }
        var s = draft.stations[index]
        let points = (try? resolved().solved()) ?? draft.stations.map(\.point)
        s.point = kind == .none ? points[index] : (kind == .offset ? points[index] - points[index - 1] : .zero)
        s.relation = nil; s.reference = nil; s.length = nil; s.equalLength = nil; s.angleDegrees = nil
        switch kind {
        case .none: s.link = nil
        case .offset: s.link = .init(.offset, source: index)
        case .between: s.link = .init(.between, source: 1, pivot: index, fraction: 0.5)
        case .rotate: s.link = .init(.rotate, source: index, axis: .z, degrees: 90)
        case .mirror: s.link = .init(.mirror, source: index, axis: .x)
        }
        draft.stations[index] = s
    }

    private var incoming: some View {
        let station = draft.stations[index], relation = station.relation ?? .free, linked = station.equalLength == true
        let referenced = [.parallel, .perpendicular, .angle].contains(relation)
        return VStack(alignment: .leading, spacing: 9) {
            Picker("Incoming", selection: .map($draft.stations[index], get: { $0.relation ?? .free }, set: { s, r in
                s.relation = r; s.angleDegrees = r == .angle ? 45 : nil
                if ![.parallel, .perpendicular, .angle].contains(r), !linked { s.reference = nil }
            })) {
                ForEach(SpatialSketch.Relation.allCases, id: \.self) { r in
                    if index >= 2 || ![.angle, .parallel, .perpendicular].contains(r) { Text(r.rawValue.capitalized).tag(r) }
                }
            }
            if relation == .angle {
                LabeledContent("Turn °") { TextField("Degrees", value: .optional($draft.stations[index].angleDegrees, default: 45), format: .number) }
            }
            if index >= 2 {
                Toggle("Match reference length", isOn: .map($draft.stations[index], get: { $0.equalLength == true }, set: { s, on in
                    s.equalLength = on ? true : nil
                    if on { s.length = nil } else if !referenced { s.reference = nil }
                }))
                if linked || referenced {
                    Picker("Reference", selection: .map($draft.stations[index].reference, get: { $0 ?? 0 }, set: { $0 = $1 == 0 ? nil : $1 })) {
                        Text("Previous leg").tag(0)
                        ForEach(2...max(2, index), id: \.self) { n in Text("Leg \(n - 1) → \(n)").tag(n) }
                    }
                }
            }
            if !linked {
                HStack {
                    Toggle("Length", isOn: Binding(get: { draft.stations[index].length != nil }, set: { on in
                        guard index > 0 else { return }
                        let p = (try? resolved().solved()) ?? draft.stations.map(\.point)
                        draft.stations[index].length = on ? simd_distance(p[index], p[index - 1]) : nil
                    }))
                    if station.length != nil {
                        TextField("mm", value: .optional($draft.stations[index].length, default: 0), format: .number)
                    }
                }
            }
        }
    }

    @ViewBuilder private var bendControls: some View {
        HStack {
            Toggle("Bend radius", isOn: .toggle($draft.stations[index].bendRadius, default: 5))
            if draft.stations[index].bendRadius != nil {
                TextField("mm", value: .optional($draft.stations[index].bendRadius, default: 0), format: .number)
            }
        }
        if let radius = draft.stations[index].bendRadius {
            Button("Use radius on all turns") {
                guard let p = try? resolved().solved() else { return }
                for i in p.indices where draft.closed || (i > 0 && i + 1 < p.count) {
                    let a = p[i] - p[(i + p.count - 1) % p.count], b = p[(i + 1) % p.count] - p[i]
                    if simd_length(simd_cross(simd_normalize(a), simd_normalize(b))) > 1e-6 { draft.stations[i].bendRadius = radius }
                }
            }
        }
    }

    @ViewBuilder private func scheduleView(_ route: SpatialSketch.BendSchedule) -> some View {
        Divider()
        Text(String(format: "Centerline   %.3f mm", route.lengthMM)).font(.headline.monospacedDigit())
        if let layout = route.layout, !layout.rows.isEmpty {
            DisclosureGroup("Tube layout") {
                Grid(alignment: .trailing, horizontalSpacing: 9) {
                    GridRow { Text("Point"); Text("Feed mm"); Text("Roll °"); Text("Bend °") }
                    ForEach(layout.rows, id: \.station) { row in
                        GridRow {
                            Button("\(row.station)") { index = row.station - 1 }.buttonStyle(.link)
                            Text(String(format: "%.2f", row.feedMM)); Text(String(format: "%.2f", row.rollDegrees)); Text(String(format: "%.2f", row.turnDegrees))
                        }
                    }
                }.font(.caption.monospacedDigit())
                Text(String(format: "Tail %.2f mm · First bend sets zero roll.", layout.tailMM)).font(.caption)
                Button("Copy layout as CSV") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(layout.csv, forType: .string)
                }
            }
        }
        DisclosureGroup("Bend schedule") {
            Grid(alignment: .trailing, horizontalSpacing: 9) {
                GridRow { Text("Leg"); Text("Run mm"); Text("Turn °"); Text("Arc mm") }
                ForEach(route.legs, id: \.fromStation) { leg in
                    GridRow {
                        Text("\(leg.fromStation)–\(leg.toStation)"); Text(String(format: "%.2f", leg.straightMM))
                        Text(leg.bend.map { String(format: "%.1f", $0.turnDegrees) } ?? "–")
                        Text(leg.bend.map { String(format: "%.2f", $0.arcLengthMM) } ?? "–")
                    }
                }
            }.font(.caption.monospacedDigit())
        }
    }

    private func vector(_ point: Binding<SIMD3<Double>>) -> some View {
        HStack {
            ForEach(0..<3, id: \.self) { i in
                VStack(alignment: .leading) {
                    Text(["X", "Y", "Z"][i]).foregroundStyle(.secondary).font(.caption)
                    TextField("mm", value: .map(point, get: { $0[i] }, set: { $0[i] = $1 }), format: .number)
                }
            }
        }
    }
    private func apply() {
        working = true; var candidate = edit
        do {
            var path = try resolved()
            candidate.expressions = try SkeletonCoordinate.resolve(coordinates, on: &path, existing: edit.expressions, in: document.part.package.manifest)
            candidate.value = .path(path)
        } catch { self.error = error.localizedDescription; working = false; return }
        task = Task { @MainActor in
            defer { working = false }
            do { _ = try await candidate.apply(document, revision: revision, preview: false); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// A press captures the selected point in a stack. Only a click without
/// a drag should advance the selection to the next point in that stack.
struct SpatialStationHit: Equatable {
    let pressed, clicked: Int

    init?(_ points: [CGPoint], at location: CGPoint, selected: Int) {
        let dist = { (a: CGPoint, b: CGPoint) in hypot(a.x - b.x, a.y - b.y) }
        let distances = points.map { dist($0, location) }
        guard let nearest = points.indices.min(by: { distances[$0] < distances[$1] }), distances[nearest] < 14 else { return nil }
        let stack = points.indices.filter { dist(points[$0], points[nearest]) < 2 }
        if let position = stack.firstIndex(of: selected) { pressed = selected; clicked = stack[(position + 1) % stack.count] }
        else { pressed = nearest; clicked = nearest }
    }
}

private struct SpatialCanvas: View {
    @Binding var sketch: SpatialSketch
    @Binding var index: Int
    @Binding var error: String
    let solution: SpatialSketch.Solution?
    let rule: SpatialSketch.Constraint?
    let resolved: SpatialSketch
    let cachedPath: [SIMD3<Double>]?
    let cachedSchedule: SpatialSketch.BendSchedule?
    private struct ViewState {
        var yaw = 0.57, pitch = 0.49, pitchMM = 5.0
        var plane = 0, snap = false
        var orbit: SIMD2<Double>?, nextOnClick: Int?
        var drag: (point: SIMD3<Double>, scale: Double, center: SIMD3<Double>)?
    }
    @State private var ui = ViewState()
    private typealias P = SIMD3<Double>
    /// Give the active station priority when the view stacks points along
    /// the line of sight. Smaller dots keep crowded neighbors selectable.
    private func drawStations(_ ctx: inout GraphicsContext, at points: [CGPoint]) {
        let source = sketch.stations[index].link?.source
        var badges = [Int](), dots = [Int](), order = [index]
        if let source, points.indices.contains(source - 1), source - 1 != index { order.append(source - 1) }
        order.append(contentsOf: points.indices.filter { $0 != index && $0 + 1 != source })
        for i in order {
            let q = points[i]
            if badges.contains(where: { hypot(points[$0].x - q.x, points[$0].y - q.y) < 22 }) { dots.append(i) } else { badges.append(i) }
        }
        for i in dots {
            let q = points[i]
            ctx.fill(Path(ellipseIn: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)), with: .color(.white))
        }
        for i in badges.reversed() {
            let q = points[i], selected = i == index, ink = Color(red: 0.045, green: 0.10, blue: 0.16)
            let marker = Path(ellipseIn: CGRect(x: q.x - 10, y: q.y - 10, width: 20, height: 20))
            let driven = rule?.stations.contains(i + 1) == true || source == i + 1, locked = solution?.mobility[i] == 0
            let accent: Color = selected ? .orange : driven ? .mint : locked ? .cyan : .white
            ctx.fill(marker, with: .color(selected ? accent : ink))
            ctx.stroke(marker, with: .color(accent), lineWidth: source == i + 1 ? 2 : 1)
            ctx.draw(Text(String(i + 1)).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundColor(selected ? ink : accent), at: q)
        }
    }
    var body: some View {
        let points = solution?.points ?? sketch.stations.map(\.point), path = cachedPath ?? points
        // Include sharp construction intersections even when generous bend
        // radii move the actual path far inside those corners.
        let extent = path + points, low = extent.reduce(points[0], simd_min), high = extent.reduce(points[0], simd_max)
        let center = ui.drag?.center ?? (low + high) / 2
        let radius = max(10, extent.map { simd_distance($0, center) }.max() ?? 0)
        let u = P(cos(ui.yaw), sin(ui.yaw), 0), v = P(-sin(ui.yaw) * sin(ui.pitch), cos(ui.yaw) * sin(ui.pitch), cos(ui.pitch))
        return GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let scale = ui.drag?.scale ?? max(1, min(w - 36, h - 132)) * 0.5 / radius
            let xy: (P) -> CGPoint = { CGPoint(x: w / 2 + simd_dot($0 - center, u) * scale, y: h / 2 - 9 - simd_dot($0 - center, v) * scale) }
            ZStack {
                LinearGradient(colors: [Color(red: 0.065, green: 0.092, blue: 0.14), Color(red: 0.12, green: 0.18, blue: 0.23)], startPoint: .top, endPoint: .bottomTrailing)
                Canvas { ctx, _ in
                    func line(_ pts: [P], _ color: Color, _ width: CGFloat) {
                        var curve = Path(); curve.addLines(pts.map(xy)); ctx.stroke(curve, with: .color(color), lineWidth: width)
                    }
                    let x = P(1, 0, 0), y = P(0, 1, 0), z = P(0, 0, 1), a = ui.plane == 2 ? y : x, b = ui.plane == 0 ? y : z
                    for i in -8...8 {
                        let delta = Double(i) * (ui.snap ? ui.pitchMM : radius / 8); var o = points[index]
                        if ui.snap { for k in 0..<3 where a[k] + b[k] != 0 { o[k] = (o[k] / ui.pitchMM).rounded() * ui.pitchMM } }
                        line([o + delta * a - radius * b, o + delta * a + radius * b], .white.opacity(0.1), 1)
                        line([o + delta * b - radius * a, o + delta * b + radius * a], .white.opacity(0.1), 1)
                    }
                    line(points, .white.opacity(0.3), 1)
                    if let link = sketch.stations[index].link, link.source > 0, link.source <= points.count {
                        line([points[link.source - 1], points[index]], .mint, 1.5)
                        if let pivot = link.pivot, pivot > 0, pivot <= points.count { line([points[pivot - 1], points[index]], .mint.opacity(0.65), 1) }
                    }
                    line(path, .cyan, 2.5)
                    let activeLeg = cachedSchedule?.legs.first { $0.toStation == index + 1 }
                    if let bend = activeLeg?.bend {
                        line([bend.start, bend.center, bend.end], .orange.opacity(0.85), 1.5)
                        ctx.draw(Text(String(format: "R %.2f", bend.radiusMM)).font(.caption.bold()).foregroundColor(.orange), at: xy(bend.center), anchor: .topLeading)
                    }
                    if let rule {
                        let nodes = rule.stations.compactMap { points.indices.contains($0 - 1) ? xy(points[$0 - 1]) : nil }
                        if nodes.count >= 2 {
                            var guide = Path()
                            if nodes.count == 4 && rule.kind != .coplanar {
                                guide.addLines(Array(nodes.prefix(2))); guide.move(to: nodes[2]); guide.addLine(to: nodes[3])
                            } else { guide.addLines(nodes) }
                            ctx.stroke(guide, with: .color(.mint), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                        }
                        let value = rule.value.map { String(format: "  %.2f%@", $0, rule.kind == .angle ? "°" : " mm") } ?? ""
                        ctx.draw(Text(rule.displayName + value).font(.caption.bold()).foregroundColor(.mint), at: CGPoint(x: w / 2, y: 52))
                    }
                    drawStations(&ctx, at: points.map(xy))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    let dx = event.translation.width, dy = event.translation.height
                    if ui.drag == nil && ui.orbit == nil {
                        if let hit = SpatialStationHit(points.map(xy), at: event.startLocation, selected: index) {
                            ui.nextOnClick = hit.clicked; index = hit.pressed; ui.drag = (points[hit.pressed], scale, center)
                        } else { ui.orbit = [ui.yaw, ui.pitch] }
                    }
                    if let orbit = ui.orbit {
                        ui.yaw = orbit.x + dx * 0.009; ui.pitch = min(1.52, max(-1.52, orbit.y + dy * 0.009))
                    } else if let drag = ui.drag, abs(dx) + abs(dy) > 1 {
                        ui.nextOnClick = nil
                        let a = ui.plane == 2 ? 1 : 0, b = ui.plane == 0 ? 1 : 2, det = u[a] * v[b] - v[a] * u[b]
                        guard abs(det) > 0.03 else { return }
                        var point = drag.point
                        point[a] += (dx * v[b] + dy * u[b]) / (det * drag.scale)
                        point[b] += (-dy * u[a] - dx * v[a]) / (det * drag.scale)
                        if ui.snap {
                            point[a] = (point[a] / ui.pitchMM).rounded() * ui.pitchMM
                            point[b] = (point[b] / ui.pitchMM).rounded() * ui.pitchMM
                        }
                        if sketch.constraints?.isEmpty == false {
                            do { var moved = resolved; try moved.drag(station: index + 1, to: point); sketch = moved; error = "" }
                            catch { self.error = error.localizedDescription }
                        } else if sketch.stations[index].link != nil { sketch.stations[index].point += point - points[index] }
                        else { sketch.stations[index].point = point }
                    }
                }.onEnded { _ in
                    if let next = ui.nextOnClick, sketch.stations.indices.contains(next) { index = next }
                    ui.nextOnClick = nil; ui.drag = nil; ui.orbit = nil
                })
                VStack {
                    Picker("Drag plane", selection: $ui.plane) { Text("XY").tag(0); Text("XZ").tag(1); Text("YZ").tag(2) }
                        .pickerStyle(.segmented).frame(width: 235)
                    Spacer()
                    HStack {
                        Toggle("Snap", isOn: $ui.snap)
                        Picker("Grid", selection: $ui.pitchMM) {
                            ForEach([0.1, 0.5, 1, 2, 5, 10, 25], id: \.self) { Text(String(format: "%g mm", $0)).tag($0) }
                        }.labelsHidden().frame(width: 90).disabled(!ui.snap)
                        Button("Face plane") { ui.yaw = ui.plane == 2 ? .pi / 2 : 0; ui.pitch = ui.plane == 0 ? .pi / 2 : 0 }
                        Button("Isometric") { ui.yaw = 0.7854; ui.pitch = 0.61548 }
                    }.controlSize(.small)
                    Text("Drag a point on the plane or drag the background to orbit.").font(.caption)
                }.padding(12).environment(\.colorScheme, .dark).foregroundStyle(.white)
            }.clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

extension MacCadMCP {
    private static let sectionOffset: Object = ["type":"array","items":number,"minItems":2,"maxItems":2]
    static let spatialLoftTool = tool("spatial_loft", """
    Create a sweep with one open 3D sketch ID in sources, or use profile sketch with a second closed linear profile.
    Circle or pipe width is diameter. Pipe follows a straight-leg sketch with bendRadius at every turn, including closed loops.
    On an open pipe use lineStock to replace hose/cable cut settings or clearLineStock:true to remove them.
    Set minimum centerline bend radius, straight per end and between bends, service slack, cut increment (0 exact)
    and optional available stock in mm. Read linePlan.passed, spans, centerlineMM, requiredMM with slack,
    rounded cutMM, optional remainingMM and linePlanCSV. Short stock or tight bends warn without blocking edits.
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
          "lineStock":uniformObject(["minBendRadiusMM","endStraightMM","minStraightMM","slackMM","incrementMM","stockMM"],
                                    requiring:["minBendRadiusMM","endStraightMM","minStraightMM","slackMM","incrementMM"]),
          "clearLineStock":boolean,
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
        let clearStock: Bool = try args.optional("clearLineStock") ?? false
        guard !clearStock || !args.has("lineStock") else { throw MCPFailure("Clear or set the line stock settings.") }
        let stock: SpatialLoft.LineStock? = try clearStock ? nil : args.optional("lineStock") ?? old?.lineStock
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
                                endOffset:args.optional("endOffset") ?? old?.endOffset,ease:args.optional("ease") ?? old?.ease,
                                lineStock:stock)
        let sources: [CADID] = try args.optional("sources") ?? earlier
        let edit = try SpatialEdit(.loft(p),sources:sources,editing:id,name:args.optional("name"))
        let preview = try args.optional("preview") ?? false
        let inspect = id != nil && args.values.keys.allSatisfy { ["featureID","document","revision","preview"].contains($0) }
        let result = inspect ? doc.part : try await edit.apply(doc, revision:args.required("revision"),preview:preview)
        guard let body = result.versions.first(where:{$0.key.featureId == edit.id})?.value else { throw MCPFailure("No solid was generated.") }
        var design = try json(p) as? Object ?? [:]
        design["twistDegrees"] = design.removeValue(forKey:"twist")
        var reply: Object = ["featureID":edit.id.description,"bodyID":body.id.description,"volumeMM3":body.scene.properties.volume,
                             "design":design,"sources":sources.map(\.description),"revision":doc.part.package.manifest.revision,"preview":preview]
        if p.lineStock != nil,
           case .spatial(.path(let path)) = result.package.manifest.features.first(where: { $0.id == sources.first })?.parameters,
           let plan = try p.linePlan(for: path) {
            reply["linePlan"] = try json(plan)
            reply["linePlanCSV"] = plan.csv
        }
        return reply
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
    @State private var task: Task<Void, Never>?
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
                        CasePicker("Profile", selection: $p.profile) {
                            $0 == .sections ? "Loft sections" : $0.rawValue.capitalized
                        }.onChange(of: p.profile) { _, profile in
                            p = SpatialLoft(profile: profile)
                            if profile != .sections { ids = Array(ids.prefix(1)) }
                            if profile == .sketch, let loop = options.first(where: { f in
                                if case .spatial(.path(let path)) = f.parameters { return path.closed && !ids.contains(f.id) }
                                return false
                            }) { ids.append(loop.id) }
                            if profile == .polygon { p.polygon = [[-5, -3], [5, -3], [0, 4]] }
                        }
                        ForEach(ids.indices, id: \.self) { i in
                            HStack {
                                Picker(sourceLabel(i), selection: Binding(
                                    get: { ids.indices.contains(i) ? ids[i] : edit.id },
                                    set: { if ids.indices.contains(i) { ids[i] = $0 } }
                                )) {
                                    ForEach(options, id: \.id) { Text("\($0.name)  ·  \($0.id.description.prefix(6))").tag($0.id) }
                                }
                                if p.profile == .sections && ids.count > 1 { Button("−") { if ids.indices.contains(i) { ids.remove(at: i) } } }
                            }
                        }
                        if p.profile == .sections {
                            Button("Add section or rail") { if let f = options.first(where: { !ids.contains($0.id) }) { ids.append(f.id) } }
                                .disabled(ids.count >= min(options.count, 20))
                            Stepper("Trailing rails   \(p.railCount)", value: $p.railCount, in: 0...8)
                                .onChange(of: p.railCount) { _, count in if count > 0 { p.ruled = false; p.matchCorners = nil; p.startNormal = nil; p.endNormal = nil } }
                            if p.railCount == 0 {
                                Toggle("Match corners", isOn: .optional($p.matchCorners, default: false))
                                Text("Align seams and split edges when counts differ.").font(.caption)
                            }
                            Toggle("Cubic spans", isOn: .map($p, get: { $0.cubic == true }, set: { s, on in
                                s.cubic = on; if on { s.ruled = false } else { s.startNormal = nil; s.endNormal = nil }
                            }))
                            if p.cubic == true {
                                if p.railCount == 0 {
                                    field("Start normal", .optional($p.startNormal, default: 0))
                                    field("End normal", .optional($p.endNormal, default: 0))
                                    Text("Use 0 for automatic handles. A weight of 1 follows the section normal for one projected span.").font(.caption)
                                } else { Text("Rail handles set the exact edge tangents.").font(.caption) }
                            }
                            Text("Choose closed, straight-sided loops. Add smooth guide paths last.").font(.caption)
                        } else { sweepFields }
                        if p.profile != .pipe { Toggle("Ruled between stations", isOn: $p.ruled).disabled(p.railCount > 0 || p.cubic == true) }
                    }
                }.frame(width: 310)
                Group {
                    if p.lineStock != nil, let path = pipePath {
                        LineStockReport(design: p, path: path, preview: preview)
                    } else if let preview { ReferencePlot(lines: InspectionLine.outline(preview)) }
                    else { ContentUnavailableView("Preview", systemImage: "cube.transparent", description: Text("Check the sections before applying.")) }
                }.frame(width: 350, height: 340)
            }.disabled(busy)
            EditorStatusFooter(busy: busy, status: report, onCancel: { task?.cancel(); dismiss() }, onPreview: { run(true) }, onConfirm: { run(false) })
        }.padding(20).frame(width: 730, height: 505)
        .onDisappear { task?.cancel() }
        .onChange(of: p) { preview = nil; report = "" }.onChange(of: ids) { preview = nil; report = "" }
    }

    private var pipePath: SpatialSketch? {
        guard case .spatial(.path(let route)) = options.first(where: { $0.id == ids.first })?.parameters else { return nil }
        return route
    }

    @ViewBuilder private var sweepFields: some View {
        if p.profile == .pipe {
            field("Outside diameter",$p.width)
            field("Wall (0 for solid)",$p.wall)
            Text("Use a straight-leg route with a bend radius at every turn. Closed routes are supported.").font(.caption)
            if p.lineStock == nil, let schedule = try? pipePath?.pipeSchedule(diameter:p.width) {
                Text(String(format:"Centerline   %.3f mm",schedule.lengthMM)).font(.headline.monospacedDigit())
            }
            Divider()
            Toggle("Hose & cable cut plan", isOn: .toggle($p.lineStock, default: SpatialLoft.LineStock()))
                .disabled(pipePath?.closed == true && p.lineStock == nil)
            if p.lineStock != nil {
                let stock = Binding<SpatialLoft.LineStock>.optional($p.lineStock, default: .init())
                field("Minimum bend radius", stock.minBendRadiusMM)
                field("Straight at each end", stock.endStraightMM)
                field("Straight between bends", stock.minStraightMM)
                field("Service slack", stock.slackMM)
                field("Round cut up by", stock.incrementMM)
                Toggle("Check available stock", isOn: .toggle(stock.stockMM, default: 0))
                if stock.wrappedValue.stockMM != nil {
                    field("Available length", .optional(stock.stockMM, default: 0))
                }
                Text("Enter supplier limits in mm. Zero skips a limit. Slack and rounding add stock without moving the route.").font(.caption)
            } else if pipePath?.closed == true {
                Text("Choose an open route to check end fittings and cut length.").font(.caption)
            }
        } else { sweepDimensions }
    }

    @ViewBuilder private var sweepDimensions: some View {
        if p.profile == .polygon {
            ForEach(0..<(p.polygon?.count ?? 0), id: \.self) { i in
                HStack {
                    ForEach(0..<2, id: \.self) { j in
                        TextField(j == 0 ? "X" : "Y", value: .map($p.polygon, get: { $0?.indices.contains(i) == true ? $0![i][j] : 0 },
                                                                  set: { if $0?.indices.contains(i) == true { $0?[i][j] = $1 } }), format: .number)
                    }
                    Button("−") { if p.polygon?.indices.contains(i) == true { p.polygon?.remove(at: i) } }.disabled((p.polygon?.count ?? 0) <= 3)
                }
            }
            Button("Add vertex") { p.polygon?.append([0, 0]) }.disabled((p.polygon?.count ?? 0) >= 64)
        } else if p.profile == .sketch {
            Text("Use an open path and a closed linear 3D sketch. The first profile edge sets local X. The vertex mean sits on the path.").font(.caption)
            if ids.count == 1 { Button("Add profile") { if let f = options.first(where: { !ids.contains($0.id) }) { ids.append(f.id) } } }
        } else {
            field(p.profile == .circle ? "Diameter" : "Width", $p.width)
            if p.profile != .circle { field("Height", $p.height) }
            if p.profile != .ellipse { field("Wall (0 for solid)", $p.wall) }
        }
        field("End scale", $p.endScale)
        if p.profile != .circle { field("Twist °", $p.twist) }
        Toggle("Ease between sections", isOn: .optional($p.ease, default: false))
        controls
        DisclosureGroup("Section height and offset") {
            Text("Offsets follow local X and Y after twisting. Height follows Scale unless overridden.").font(.caption)
            ForEach(0..<(p.controls?.count ?? 0), id: \.self) { i in Text("Section \(i + 1)").font(.headline); placement(i) }
            Text("End").font(.headline); placement(nil)
        }
        Toggle("Set start axis", isOn: .map($p, get: { $0.up != nil }, set: { s, on in s.up = on ? [0, 0, 1] : nil; if !on { s.fixedUp = nil } }))
        if p.up != nil {
            Toggle("Hold axis along path", isOn: .optional($p.fixedUp, default: false))
            HStack {
                ForEach(0..<3, id: \.self) { i in
                    TextField(["X", "Y", "Z"][i], value: .map($p.up, get: { $0?[i] ?? 0 }, set: { $0?[i] = $1 }), format: .number)
                }
            }
        }
    }
    private func placementBinding<T>(_ i: Int?, end: WritableKeyPath<SpatialLoft, T?>,
                                     control: WritableKeyPath<SpatialLoft.Control, T?>) -> Binding<T?> {
        Binding(get: { i.map { p.controls?.indices.contains($0) == true ? p.controls?[$0][keyPath: control] : nil } ?? p[keyPath: end] },
                set: { value in
                    guard let i else { p[keyPath: end] = value; return }
                    if p.controls?.indices.contains(i) == true { p.controls?[i][keyPath: control] = value }
                })
    }

    @ViewBuilder private func placement(_ i: Int?) -> some View {
        let height = placementBinding(i, end: \.endHeightScale, control: \.heightScale)
        let offset = placementBinding(i, end: \.endOffset, control: \.offset)
        if p.profile != .circle {
            HStack {
                Toggle("Independent height", isOn: .toggle(height, default: i.map { controlValue($0, \.scale).wrappedValue } ?? p.endScale))
                if height.wrappedValue != nil {
                    TextField("Scale", value: .optional(height, default: 1), format: .number).frame(width: 76).accessibilityLabel("Height scale")
                }
            }
        }
        HStack {
            Text("Offset mm")
            ForEach(0..<2, id: \.self) { axis in
                Text(axis == 0 ? "X" : "Y").foregroundStyle(.secondary)
                TextField("mm", value: .map(offset, get: { $0?[axis] ?? 0 }, set: { cur, value in
                    var v = cur ?? .zero; v[axis] = value; cur = v == .zero ? nil : v
                }), format: .number)
            }
        }
    }

    private func sourceLabel(_ i: Int) -> String {
        p.profile == .sketch ? (i == 0 ? "Path" : "Profile")
            : p.profile != .sections ? "Path"
            : i < ids.count - p.railCount ? "Section \(i + 1)" : "Rail \(i + 1 - ids.count + p.railCount)"
    }

    private func controlValue(_ index: Int, _ key: WritableKeyPath<SpatialLoft.Control, Double>) -> Binding<Double> {
        .map($p.controls, get: { $0?.indices.contains(index) == true ? $0![index][keyPath: key] : 0 },
             set: { if $0?.indices.contains(index) == true { $0?[index][keyPath: key] = $1 } })
    }

    @ViewBuilder private var controls: some View {
        let list = p.controls ?? []
        Divider()
        HStack {
            Text("Intermediate sections").font(.headline); Spacer()
            Button {
                var track = list
                let stops = [SpatialLoft.Control(fraction: 0, scale: 1)] + list + [.init(fraction: 1, scale: p.endScale, twistDegrees: p.twist, heightScale: p.endHeightScale, offset: p.endOffset)]
                let gaps = zip(stops, stops.dropFirst()).map { $1.fraction - $0.fraction }
                if let largest = gaps.max(), let i = gaps.firstIndex(of: largest) {
                    let a = stops[i], b = stops[i + 1]
                    let h = ((a.heightScale ?? a.scale) + (b.heightScale ?? b.scale)) / 2, off = ((a.offset ?? .zero) + (b.offset ?? .zero)) / 2
                    track.insert(.init(fraction: (a.fraction + b.fraction) / 2, scale: (a.scale + b.scale) / 2,
                                       twistDegrees: (a.twistDegrees + b.twistDegrees) / 2,
                                       heightScale: a.heightScale == nil && b.heightScale == nil ? nil : h,
                                       offset: off == .zero ? nil : off), at: i)
                    p.controls = track
                }
            } label: { Image(systemName: "plus") }.disabled(list.count >= 12).help("Add a section in the longest interval")
        }
        if !list.isEmpty {
            Grid(horizontalSpacing: 6) {
                GridRow { Text("Fraction"); Text("Scale"); if p.profile != .circle { Text("Twist °") } }.font(.caption)
                ForEach(list.indices, id: \.self) { i in
                    GridRow {
                        TextField("Fraction", value: controlValue(i, \.fraction), format: .number)
                        TextField("Scale", value: controlValue(i, \.scale), format: .number)
                        if p.profile != .circle { TextField("Turn", value: controlValue(i, \.twistDegrees), format: .number) }
                        Button("−") { if p.controls?.indices.contains(i) == true { p.controls?.remove(at: i) } }
                    }
                }
            }
            Text("Use fractions between 0 and 1 in ascending order.").font(.caption)
        }
    }

    private func field(_ label: String, _ binding: Binding<Double>) -> some View {
        HStack { Text(label); Spacer(); TextField("mm", value: binding, format: .number).frame(width: 90) }
    }
    private func run(_ checking: Bool) {
        busy = true; report = "Building…"; var item = edit; item.value = .loft(p); item.sources = ids
        task = Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await item.apply(document, revision: revision, preview: checking)
                if !checking { dismiss(); return }
                if let body = result.versions.first(where: { $0.key.featureId == item.id })?.value {
                    preview = body.scene.mesh; report = String(format: "Volume   %.2f mm³", body.scene.properties.volume)
                }
            } catch { report = error.localizedDescription }
        }
    }
}

/// Distances along the modeled centerline. The extra blank length has no
/// determined location on the route, so it stays out of the span strip.
private struct LineStockReport: View {
    let design: SpatialLoft
    let path: SpatialSketch
    let preview: DisplayMesh?
    @State private var selected: Int?

    var body: some View {
        switch Result(catching: { try design.linePlan(for: path) }) {
        case .success(let plan?):
            VStack(spacing: 8) {
                routePlot(plan)
                summary(plan)
            }.onChange(of: path) { selected = nil }
        case .failure(let error):
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        case .success(nil):
            EmptyView()
        }
    }

    private func routePlot(_ plan: SpatialLoft.LinePlan) -> some View {
        var lines = preview.map(InspectionLine.outline) ?? []
        var errors = [InspectionLine](), highlighted = [InspectionLine]()
        for (index, span) in plan.spans.enumerated() {
            let edges: [InspectionLine]
            if let bend = plan.schedule.legs[span.toStation - 2].bend, span.radiusMM != nil {
                edges = (0..<24).map { i in
                    InspectionLine(bend.position(Double(i) / 24), bend.position(Double(i + 1) / 24))
                }
            } else {
                edges = [InspectionLine(plan.schedule.legs[span.fromStation - 1].start,
                                        plan.schedule.legs[span.toStation - 2].end)]
            }
            lines += edges
            if !span.passed { errors += edges }
            if selected == index { highlighted = edges }
        }
        return ReferencePlot(lines: lines, overlay: highlighted, errors: errors)
            .accessibilityLabel("Hose and cable route. Select a row to highlight a straight or bend.")
    }

    private func summary(_ plan: SpatialLoft.LinePlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(String(format: "Cut %.3f mm", plan.cutMM),
                      systemImage: plan.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.headline).foregroundStyle(plan.passed ? Color.primary : Color.orange)
                    .accessibilityValue(plan.passed ? "Checks passed" : "Review stock or route")
                Spacer()
                Button("Copy CSV") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(plan.csv, forType: .string)
                }.controlSize(.small).help("Copy the cut length and all tangent and bend checks")
            }
            Text(String(format: "Route %.3f  ·  With slack %.3f mm", plan.centerlineMM, plan.requiredMM))
            Canvas { context, size in
                for span in plan.spans {
                    let color: Color = span.passed ? (span.radiusMM == nil ? .secondary : .accentColor) : .orange
                    let scale = size.width / plan.centerlineMM
                    let rect = CGRect(x: span.startMM * scale, y: 0,
                                      width: (span.endMM - span.startMM) * scale, height: size.height)
                    context.fill(Path(rect), with: .color(color))
                }
            }.frame(height: 7).clipShape(Capsule()).accessibilityHidden(true)
            if let remaining = plan.remainingMM {
                Text(String(format: remaining < -1e-8 ? "Short %.3f mm" : "Stock left %.3f mm", abs(remaining)))
                    .foregroundStyle(remaining < -1e-8 ? Color.orange : Color.primary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(plan.spans.indices, id: \.self) { index in
                        Button {
                            selected = selected == index ? nil : index
                        } label: {
                            row(plan.spans[index]).contentShape(Rectangle())
                                .background(selected == index ? Color.accentColor.opacity(0.14) : Color.clear)
                        }
                        .buttonStyle(.plain).help("Highlight this span on the route")
                        .accessibilityAddTraits(selected == index ? .isSelected : [])
                    }
                }
            }.frame(height: 62)
        }
        .font(.caption.monospacedDigit()).padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ span: SpatialLoft.LinePlan.Span) -> some View {
        HStack {
            let straight = span.radiusMM == nil
            Image(systemName: span.passed ? "checkmark" : "exclamationmark.triangle.fill")
                .frame(width: 13).accessibilityLabel(span.passed ? "Pass" : "Below minimum")
            Text(straight ? "Straight \(span.fromStation)–\(span.toStation)" : "Bend \(span.toStation) · R")
            Spacer()
            Text(String(format: "%.2f / %.2f min mm", span.actualMM, span.minimumMM))
        }
        .foregroundStyle(span.passed ? (span.radiusMM == nil ? Color.primary : Color.accentColor) : Color.orange)
        .accessibilityElement(children: .combine)
    }
}
