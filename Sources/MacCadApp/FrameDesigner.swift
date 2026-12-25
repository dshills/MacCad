import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct FramePiece: Codable, Identifiable {
    let featureID, bodyID, source: CADID
    let name: String
    let member: FrameMember
    let cut: FrameMember.Cut
    var formulas: [String:String] = [:]
    var id: CADID { featureID }

    static func list(_ part:PartEvaluation, source:CADID? = nil) throws -> [Self] {
        var stations: [CADID:[SIMD3<Double>]] = [:]
        var rows: [Self] = []
        var paths: [CADID:SpatialSketch] = [:]
        for feature in part.package.manifest.features {
            if case .spatial(.path(let path)) = feature.parameters { paths[feature.id] = path }
            guard case .spatial(.member(let member)) = feature.parameters, feature.enabled,
                  let id = feature.inputs.first?.producer, source == nil || source == id else { continue }
            guard part.states[feature.id] == .valid, let body = feature.outputs.first?.bodyId,
                  let path = paths[id] else {
                throw MCPFailure("Resolve the frame member “\(feature.name)” before using its cut list.")
            }
            if stations[id] == nil { stations[id] = try path.solved() }
            rows.append(Self(featureID:feature.id, bodyID:body, source:id, name:feature.name,
                             member:member, cut:try member.cut(on:stations[id] ?? []),formulas:FrameOperation.links(feature.expressions)))
        }
        return rows
    }

    static func csv(_ pieces:[Self]) -> String {
        var lines = ["Member,Feature ID,Body ID,Skeleton ID,From,To,Profile,Width mm,Height mm,Wall mm,Roll deg,Center mm,Blank mm,Start deg,End deg,Start normal X,Y,Z,End normal X,Y,Z,Start joint,End joint,Start stock mm,End stock mm,Start gap mm,End gap mm,Flange mm"]
        func number(_ n:Double) -> String { String(format:"%.6f", locale:Locale(identifier:"en_US_POSIX"), n) }
        for row in pieces {
            let m = row.member, c = row.cut
            let n = c.start.inwardNormal, e = c.end.inwardNormal
            let text = row.name.trimmingCharacters(in:.whitespacesAndNewlines)
            let prefix = text.first.map { "=+-@".contains($0) } == true ? "'" : ""
            let name = "\"" + prefix + text.replacingOccurrences(of:"\"",with:"\"\"") + "\""
            let keys = [name,row.featureID.description,row.bodyID.description,row.source.description,
                        String(m.from),String(m.to),m.profile.rawValue]
            let dims = [m.width,m.height ?? m.width,m.wall ?? 0,m.rollDegrees ?? 0,c.lengthMM,c.blankMM]
            let angles = [c.start.angleDegrees,c.end.angleDegrees,n.x,n.y,n.z,e.x,e.y,e.z]
            func kind(_ miter:Int?, _ butt:Int?, _ saddle:Int?) -> String {
                if let saddle { return "Saddle to " + String(saddle) }
                if let butt { return "Butt to " + String(butt) }
                if let miter { return "Miter to " + String(miter) }
                return "Square"
            }
            let ends = [kind(m.startMiter,m.startButt,m.startSaddle), kind(m.endMiter,m.endButt,m.endSaddle),
                        m.startStock.map(number) ?? "", m.endStock.map(number) ?? "", number(m.startGap ?? 0), number(m.endGap ?? 0),
                        m.profile.openSection ? number(m.flangeThickness ?? m.wall ?? 0) : ""]
            let fields = keys + dims.map(number) + angles.map(number)
            lines.append((fields + ends).joined(separator:","))
        }
        return lines.joined(separator:"\r\n") + "\r\n"
    }
}

struct FrameOperation {
    var member: FrameMember
    var name: String?
    var editing: CADID?
    // Missing on an update preserves the existing links. An explicit map
    // replaces them so a caller can also return to fixed dimensions.
    var formulas: [String:String]?

    static func links(_ expressions: [FeatureExpression]) -> [String:String] {
        var result: [String:String] = [:]
        for item in expressions {
            if case .frame(let key) = item.field { result[key.rawValue] = item.formula.text }
        }
        return result
    }

    func resolved(in manifest: PartManifest) throws -> (FrameMember, [FeatureExpression]) {
        let prior = editing.flatMap { id in manifest.features.first { $0.id == id }?.expressions } ?? []
        let links = formulas ?? Self.links(prior)
        var m = member
        var expressions: [FeatureExpression] = []
        for key in links.keys.sorted() {
            guard let dimension = FrameMember.Dimension(rawValue:key), m.dimensions.contains(dimension),
                  let text = links[key] else {
                throw MCPFailure("Remove the unavailable frame expression “\(key)” or change the profile or joint.")
            }
            let field = ModelInputError.Field.frame(dimension)
            let previous = prior.first { $0.field == field && $0.formula.text == text }?.formula
            let f = try previous ?? ParameterFormula(text,unit:.mm,locale:Locale(identifier:"en_US_POSIX"))
            m.set(dimension,to:try manifest.evaluateParameterFormula(f,as:dimension.kind))
            expressions.append(FeatureExpression(field:field,formula:f))
        }
        return (m,expressions)
    }

    @MainActor static func apply(_ operations:[Self], source:CADID, in document:SceneDocument,
                                 revision:UInt64, preview:Bool) async throws -> [FramePiece] {
        var package = document.part.package
        guard document.canStartFeature, !document.isExporting, (1...128).contains(operations.count),
              let root = document.part.package.manifest.features.first(where: { $0.id == source }), document.part.states[source] == .valid,
              case .spatial(.path(let sketch)) = root.parameters else {
            throw MCPFailure("Finish editing and select a valid 3D sketch for 1–128 members.")
        }
        let points = try sketch.solved()
        var ids = Set<CADID>()
        var selection:CADID?
        for op in operations {
            let (resolved,expressions) = try op.resolved(in:document.part.package.manifest)
            _ = try resolved.cut(on:points)
            let name = op.name?.trimmingCharacters(in:.whitespacesAndNewlines)
            guard name?.isEmpty != true else { throw MCPFailure("Enter a name or omit the field.") }
            let parameters = Feature.Parameters.spatial(.member(resolved))
            if let id = op.editing {
                guard ids.insert(id).inserted, let i = package.manifest.features.firstIndex(where: { $0.id == id }),
                      package.manifest.features[i].enabled, package.manifest.features[i].inputs == [.featureSource(source)],
                      case .spatial(.member) = package.manifest.features[i].parameters else {
                    throw MCPFailure("Edit each enabled member of this skeleton only once.")
                }
                package.manifest.features[i].parameters = parameters
                package.manifest.features[i].expressions = expressions
                if let name { package.manifest.features[i].name = name }
                selection = id
            } else {
                let label = name ?? "Member \(op.member.from)–\(op.member.to)"
                let feature = Feature(parameters, inputs:[.featureSource(source)], name:label, expressions:expressions, componentID:root.componentID)
                ids.insert(feature.id)
                package.manifest.features.append(feature)
                selection = feature.id
            }
        }
        let candidate = try await document.evaluateMCPModel(at:revision,selection:selection,preview:preview) { history in
            let proposed = try await history.prepare(package,editing:selection)
            guard ids.allSatisfy({ proposed.result.states[$0] == .valid }) else {
                throw MCPFailure("Member generation failed. Check the profile and joint trims.")
            }
            _ = try FramePiece.list(proposed.result,source:source)
            return proposed
        }
        return try FramePiece.list(candidate,source:source).filter { ids.contains($0.featureID) }
    }
}

extension MacCadMCP {
    static let frameTool = tool("frame", """
    Read the current frame cut list and CSV. Optionally filter by source (3D sketch feature ID). To create or
    replace straight members in one revision, give source and members. from/to are one-based master stations.
    Width is the full size or circle diameter in mm. Height defaults to width. Positive wall creates tubing on
    round or rectangular stock. For angle, channel, tee or iBeam use wall for web thickness and optional
    flangeThickness (defaults to wall). The path runs through the section bounds center. Height points toward projected +Z (+X for vertical axes) before roll. A startMiter or endMiter is
    the third station on the adjacent member, use on both meeting pieces. For a butt joint use startButt or
    endButt with the neighboring station and startStock or endStock for the through member thickness.
    For a cylindrical fishmouth use startSaddle or endSaddle with the neighboring station and startStock or
    endStock for the rail outside diameter, larger than the branch diameter or rectangular diagonal. Gaps
    shorten along the member. Supply featureID on a row to replace its geometry. Edits return affected pieces.
    Optional formulas maps dimension keys to mm or degree expressions that override numeric values.
    Omit to preserve links on an edit, or pass {} to remove them. Use the same length parameter for
    rail width and the mating startStock/endStock. Return the complete formulas object to keep other links.
    """,["revision":integer,"source":string,"preview":boolean,
         "members":["type":"array","minItems":1,"maxItems":128,"items":modelingObject([
            "formulas":formulaObject(FrameMember.Dimension.allCases.map(\.rawValue)),
            "featureID":string,"name":string,"from":integer,"to":integer,"profile":choice(FrameMember.Profile.allCases.map(\.rawValue)),
            "width":number,"height":number,"wall":number,"rollDegrees":number,"flangeThickness":number,
            "startGap":number,"endGap":number,"startMiter":integer,"endMiter":integer,
            "startButt":integer,"endButt":integer,"startSaddle":integer,"endSaddle":integer,"startStock":number,"endStock":number
         ],requiring:["from","to","profile","width"])] as Object],requiring:["revision"])

    func frame(_ args:Arguments, in doc:SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let preview = try args.optional("preview") ?? false
        let source: CADID? = try args.optional("source")
        if let source {
            guard case .spatial(.path)? = doc.part.package.manifest.features.first(where: { $0.id == source })?.parameters else {
                throw MCPFailure("Choose a 3D sketch as the frame source.")
            }
        }
        let rows:[FramePiece]
        if args.values["members"] != nil {
            guard let source, let entries = try args.array("members") as? [Object], (1...128).contains(entries.count) else {
                throw MCPFailure("Supply a source sketch and 1–128 member definitions.")
            }
            let ops = try entries.map { item in
                let fields = Arguments(values:item)
                return try FrameOperation(member:Arguments.decode(item),name:fields.optional("name"),
                                          editing:fields.optional("featureID"),formulas:fields.optional("formulas"))
            }
            rows = try await FrameOperation.apply(ops,source:source,in:doc,revision:args.required("revision"),preview:preview)
        } else {
            rows = try FramePiece.list(doc.part,source:source)
        }
        return ["revision":doc.part.package.manifest.revision,"preview":preview,"members":try json(rows),
                "totalBlankMM":rows.reduce(0.0) { $0 + $1.cut.blankMM },"cutListCSV":FramePiece.csv(rows)]
    }
}

extension SceneDocument {
    func startFrameDesigner() {
        spatialEditor = SpatialEdit(.member(FrameMember()),sources:selectedFeature.map { [$0] } ?? [])
    }
}

private struct FrameJointPicker: View {
    @Binding var miter: Int?
    @Binding var butt: Int?
    @Binding var saddle: Int?
    @Binding var stock: Double?
    @Binding var gap: Double?
    let title: String
    let options: [Int]
    let stockDriven, gapDriven: Bool

    var body: some View {
        VStack(alignment:.leading) {
            HStack {
                Text(title).font(.headline)
                Picker("Joint", selection: Binding(get: { miter != nil ? 1 : butt != nil ? 2 : saddle != nil ? 3 : 0 }, set: { kind in
                    miter = kind == 1 ? options.first : nil; butt = kind == 2 ? options.first : nil
                    saddle = kind == 3 ? options.first : nil
                    stock = kind == 3 ? 25 : kind == 2 ? 8 : nil
                })) {
                    Text("Square").tag(0); Text("Miter").tag(1).disabled(options.isEmpty); Text("Butt").tag(2).disabled(options.isEmpty)
                    Text("Saddle").tag(3).disabled(options.isEmpty)
                }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
            }
            if miter != nil || butt != nil || saddle != nil {
                Picker("Adjoining station", selection: Binding(get: { miter ?? butt ?? saddle ?? 0 }, set: {
                    if miter != nil { miter = $0 } else if saddle != nil { saddle = $0 } else { butt = $0 }
                })) { ForEach(options, id: \.self) { Text("\($0)").tag($0) } }
            }
            if stock != nil {
                LabeledContent(saddle == nil ? "Through stock" : "Rail outside Ø") { TextField("mm", value: .optional($stock, default: 8), format: .number) }.disabled(stockDriven)
            }
            LabeledContent("Gap along axis") { TextField("mm", value: .optional($gap, default: 0), format: .number) }.disabled(gapDriven)
        }
    }
}

struct FrameDesigner: View {
    @ObservedObject var document: SceneDocument
    private let revision: UInt64
    private let paths: [Feature]
    @State private var source: CADID?
    @State private var member: FrameMember
    @State private var editing: CADID?
    @State private var pattern: FramePiece?
    @State private var planning = false
    @State private var formulas: [String:String]
    @State private var showFormulas: Bool
    @State private var name: String
    @State private var chain = false
    @State private var working = false
    @State private var task: Task<Void,Never>?
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    init(document:SceneDocument, edit:SpatialEdit, member:FrameMember) {
        self.document = document
        let manifest = document.part.package.manifest
        revision = manifest.revision
        let paths = manifest.features.filter { f in
            if case .spatial(.path) = f.parameters { return document.part.states[f.id] == .valid }
            return false
        }
        self.paths = paths
        let links = FrameOperation.links(manifest.features.first { $0.id == edit.id }?.expressions ?? [])
        _formulas = State(initialValue:links)
        _showFormulas = State(initialValue:!links.isEmpty)
        _member = State(initialValue:member)
        _source = State(initialValue:edit.initialSource(in:paths))
        _editing = State(initialValue:edit.editing ? edit.id : nil)
        _name = State(initialValue:manifest.features.first { $0.id == edit.id }?.name ?? "")
    }

    private var path: SpatialSketch? {
        if case .spatial(.path(let p))? = paths.first(where:{ $0.id == source })?.parameters { return p }
        return nil
    }

    private var operations: [FrameOperation] {
        let title = name.isEmpty ? nil : name
        guard chain, let path else { return [.init(member:member,name:title,editing:editing,formulas:formulas)] }
        let count = path.stations.count
        return (0..<(path.closed ? count : count-1)).map { i in
            var m = member
            m.from = i+1; m.to = (i+1)%count+1
            m.startGap = nil; m.endGap = nil
            m.startButt = nil; m.endButt = nil; m.startSaddle = nil; m.endSaddle = nil; m.startStock = nil; m.endStock = nil
            m.startMiter = path.closed || i > 0 ? (i+count-1)%count+1 : nil
            m.endMiter = path.closed || i+2 < count ? (i+2)%count+1 : nil
            return FrameOperation(member:m,name:title.map { "\($0) \(i+1)" },formulas:formulas)
        }
    }

    var body: some View {
        let points = (try? path?.solved()) ?? []
        let ops = operations
        let checks = Result { () throws -> [FrameMember.Cut] in
            guard formulas.keys.allSatisfy({ key in available.contains { $0.rawValue == key } }) else {
                throw MCPFailure("Clear the unavailable driving expression or restore the matching profile and joint.")
            }
            return try ops.map { try $0.resolved(in:document.part.package.manifest).0.cut(on:points) }
        }
        let cuts = (try? checks.get()) ?? []
        let existing = Result { try FramePiece.list(document.part,source:source) }
        let pieces = (try? existing.get()) ?? []
        return VStack(alignment:.leading,spacing:12) {
            Label("Frame Designer", systemImage:"point.3.connected.trianglepath.dotted").font(.title2.bold())
            if paths.isEmpty {
                ContentUnavailableView("Start with a 3D sketch",systemImage:"pencil.and.ruler",
                    description:Text("Use 3D Sketch to place stations at the intersections of the members."))
            } else {
                HStack(alignment:.top,spacing:20) {
                    VStack(alignment:.leading) {
                        Picker("Skeleton",selection:$source) {
                            if source == nil { Text("Choose a valid 3D sketch").tag(CADID?.none) }
                            ForEach(paths) { Text("\($0.name) · \($0.id.description.prefix(6))").tag(Optional($0.id)) }
                        }.onChange(of:source) { _,_ in reset() }
                        FrameDiagram(points:points,existing:pieces.map(\.cut),proposed:cuts,
                                     focus:chain ? [] : member.references)
                        if case .failure(let problem) = checks {
                            Text(problem.localizedDescription).foregroundStyle(.orange)
                        } else {
                            Text("\(cuts.count) proposed · \(cuts.reduce(0.0) { $0+$1.blankMM },specifier:"%.2f") mm stock")
                                .font(.headline.monospacedDigit())
                        }
                        if let cut = cuts.first, cuts.count == 1 {
                            Text("Center \(cut.lengthMM,specifier:"%.2f") mm    •    End angles \(cut.start.angleDegrees,specifier:"%.2f")° / \(cut.end.angleDegrees,specifier:"%.2f")°")
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            if cut.start.saddleAxis != nil || cut.end.saddleAxis != nil {
                                Text("Saddle angles follow the tangent at the center. Match the rail diameter before cutting.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if case .failure(let problem) = existing {
                            Text(problem.localizedDescription).foregroundStyle(.orange)
                        } else { cutList(pieces) }
                    }
                    ScrollView { controls(Array(1...max(2,points.count))).padding(.trailing,8) }.frame(width:276)
                }.disabled(working)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).lineLimit(3).help(error) }
            HStack {
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Plan Stock…") { planning = true }
                    .disabled(working || pieces.isEmpty || document.part.package.manifest.revision != revision)
                    .help("Lay out saved members from this skeleton on stock bars.")
                Spacer()
                if paths.isEmpty {
                    Button("New 3D Sketch") {
                        dismiss()
                        Task { @MainActor in await Task.yield(); document.startSpatialSketch() }
                    }
                } else {
                    Text("Dimensions in mm").font(.caption).foregroundStyle(.secondary)
                    Button(editing == nil ? "Create Frame" : "Update Member") { apply(ops) }
                        .keyboardShortcut(.defaultAction).disabled(working || cuts.isEmpty)
                }
            }
        }.padding(20).frame(width:810,height:580)
        .onDisappear { task?.cancel() }
        .onChange(of:formulas) {
            let op = FrameOperation(member:member,editing:editing,formulas:formulas)
            if let value = try? op.resolved(in:document.part.package.manifest) { member = value.0 }
        }
        .sheet(item:$pattern) { TubePatternPanel(piece:$0) }
        .sheet(isPresented:$planning) {
            FrameStockPanel(pieces:pieces,bodies:document.part.package.manifest.bodies,revision:revision)
        }
        .onChange(of:document.part.package.manifest.revision) { pattern = nil; planning = false }
    }

    private func reset() {
        formulas = [:]; showFormulas = false
        member = FrameMember(); name = ""; editing = nil; chain = false; error = ""
    }

    private func cutList(_ pieces:[FramePiece]) -> some View {
        VStack(alignment:.leading) {
            HStack {
                Text("Cut list · \(pieces.count)").font(.headline)
                Spacer()
                let selected = pieces.first { $0.id == editing && $0.member.profile == .circle && $0.member == member && $0.formulas == formulas }
                Button("Tube Wrap…") { pattern = selected }
                    .disabled(selected == nil || chain || document.part.package.manifest.revision != revision)
                    .help("Select a saved round member in the cut list for a full-scale wrap.")
                Button("New",action:reset)
                Button("Copy CSV") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(FramePiece.csv(pieces),forType:.string)
                }.disabled(pieces.isEmpty)
            }
            List(pieces) { row in
                Button {
                    formulas = row.formulas; showFormulas = !formulas.isEmpty
                    member = row.member; name = row.name; editing = row.id; chain = false; error = ""
                } label:{
                    HStack {
                        Text(row.name).lineLimit(1)
                        Spacer()
                        Text("\(row.member.from) → \(row.member.to)")
                        Text("\(row.cut.blankMM,specifier:"%.2f") mm").frame(width:105,alignment:.trailing)
                    }.contentShape(Rectangle()).monospacedDigit()
                }.buttonStyle(.plain).listRowBackground(editing == row.id ? Color.accentColor.opacity(0.2) : Color.clear)
            }.frame(height:116)
        }
    }

    private func expressionFields() -> some View {
        DisclosureGroup("Driving expressions · \(formulas.count)", isExpanded:$showFormulas) {
            Text("Use mm or degrees. Clear a formula to use the fixed value.").font(.caption).foregroundStyle(.secondary)
            ForEach(FrameMember.Dimension.allCases.filter { dimension in
                available.contains(dimension) || formulas[dimension.rawValue] != nil
            },id:\.self) { key in
                let active = available.contains(key)
                LabeledContent(key.title) {
                    TextField(active ? "Fixed" : "Clear to proceed",text:Binding(get:{ formulas[key.rawValue] ?? "" },
                        set:{ text in formulas[key.rawValue] = text.isEmpty ? nil : text }))
                        .foregroundStyle(active ? Color.primary : .orange)
                }
            }
        }
    }

    private var available: [FrameMember.Dimension] {
        member.dimensions.filter {
            !chain || ![.startGap,.endGap,.startStock,.endStock].contains($0)
        }
    }

    private func controls(_ stations:[Int]) -> some View {
        let others = stations.filter { $0 != member.from && $0 != member.to }
        return VStack(alignment:.leading,spacing:12) {
            TextField("Member name",text:$name)
            expressionFields()
            if editing == nil { Toggle("Miter every segment",isOn:$chain) }
            if !chain {
                HStack {
                    Picker("From", selection: $member.from) { ForEach(stations, id: \.self) { Text("\($0)").tag($0) } }
                    Picker("To", selection: $member.to) { ForEach(stations, id: \.self) { Text("\($0)").tag($0) } }
                }
            }
            Picker("Profile", selection: $member.profile) {
                ForEach(FrameMember.Profile.allCases, id: \.self) { Text($0.title).tag($0) }
            }.onChange(of: member.profile) { _, p in
                if p == .circle { member.height = nil }
                if !p.openSection { member.flangeThickness = nil }
                if p.openSection, (member.wall ?? 0) <= 0 {
                    member.wall = max(0.001,min(member.width,member.height ?? member.width) / 10)
                }
            }
            LabeledContent(member.profile == .circle ? "Diameter" : "Width") { TextField("Width", value: $member.width, format: .number) }.disabled(formulas["width"] != nil)
            if member.profile != .circle {
                LabeledContent("Height") { TextField("Height", value: .optional($member.height, default: member.width), format: .number) }.disabled(formulas["height"] != nil)
                LabeledContent("Roll °") { TextField("Roll", value: .optional($member.rollDegrees, default: 0), format: .number) }.disabled(formulas["rollDegrees"] != nil)
            }
            if member.profile.openSection {
                FrameSectionPreview(member:member)
                LabeledContent("Web") { TextField("Web", value: .optional($member.wall, default: 0), format: .number) }.disabled(formulas["wall"] != nil)
                Toggle("Use web thickness for flange", isOn: Binding(get:{ member.flangeThickness == nil },
                        set:{ member.flangeThickness = $0 ? nil : (member.wall ?? 1) })).disabled(formulas["flangeThickness"] != nil)
                if member.flangeThickness != nil {
                    LabeledContent("Flange") { TextField("Flange",value:.optional($member.flangeThickness, default:1),format:.number) }.disabled(formulas["flangeThickness"] != nil)
                }
            } else {
                LabeledContent("Wall · 0 for solid") { TextField("Wall", value: .optional($member.wall, default: 0), format: .number) }.disabled(formulas["wall"] != nil)
            }
            if chain {
                Text("Each straight chord gets its own body. Adjacent cuts share a plane. Match rolls at nonplanar corners.").font(.callout)
            } else {
                Divider()
                FrameJointPicker(miter:$member.startMiter,butt:$member.startButt,saddle:$member.startSaddle,stock:$member.startStock,
                                 gap:$member.startGap,title:"Start",options:others,
                                 stockDriven:formulas["startStock"] != nil,gapDriven:formulas["startGap"] != nil)
                Divider()
                FrameJointPicker(miter:$member.endMiter,butt:$member.endButt,saddle:$member.endSaddle,stock:$member.endStock,
                                 gap:$member.endGap,title:"End",options:others,
                                 stockDriven:formulas["endStock"] != nil,gapDriven:formulas["endGap"] != nil)
            }
        }
    }

    private func apply(_ ops:[FrameOperation]) {
        guard let source else { return }
        working = true
        task = Task { @MainActor in
            defer { working = false }
            do {
                _ = try await FrameOperation.apply(ops,source:source,in:document,revision:revision,preview:false)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct FrameSectionPreview: View {
    let member: FrameMember

    var body: some View {
        Canvas { c, size in
            let width = member.width, height = member.height ?? width
            guard width > 0, height > 0, width.isFinite, height.isFinite, (member.rollDegrees ?? 0).isFinite,
                  member.sectionVertices.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return }
            let angle = (member.rollDegrees ?? 0) * .pi / 180
            let spanX = abs(width*cos(angle)) + abs(height*sin(angle))
            let spanY = abs(width*sin(angle)) + abs(height*cos(angle))
            let zoom = min((size.width-40)/spanX,(size.height-24)/spanY)
            guard zoom.isFinite, zoom > 0 else { return }
            c.translateBy(x:size.width/2,y:size.height/2)
            var axes = Path()
            axes.move(to:CGPoint(x:-size.width/2+10,y:0)); axes.addLine(to:CGPoint(x:size.width/2-10,y:0))
            axes.move(to:CGPoint(x:0,y:5-size.height/2)); axes.addLine(to:CGPoint(x:0,y:size.height/2-5))
            c.stroke(axes,with:.color(.secondary.opacity(0.55)),style:StrokeStyle(lineWidth:0.7,dash:[4,3]))
            c.rotate(by:.radians(-angle))
            var path = Path()
            path.addLines(member.sectionVertices.map { CGPoint(x:zoom*$0.x,y: -zoom*$0.y) })
            path.closeSubpath()
            c.fill(path,with:.color(.accentColor.opacity(0.52)))
            c.stroke(path,with:.color(.accentColor),lineWidth:1.3)
            c.fill(Path(ellipseIn:CGRect(x:-2,y:-2,width:4,height:4)),with:.color(.primary))
        }
        .frame(height:105).background(.primary.opacity(0.045), in:RoundedRectangle(cornerRadius:7))
        .accessibilityLabel("Cross section viewed from end toward start")
    }
}

struct FrameDiagram: View {
    let points: [SIMD3<Double>]
    let existing, proposed: [FrameMember.Cut]
    let focus: [Int]
    var plate: FrameGusset.Layout? = nil
    @State private var angle = SIMD2<Double>(-.pi/4, .pi/6)
    @GestureState private var delta = SIMD2<Double>.zero

    var body: some View {
        let view = angle + delta
        let u = SIMD3<Double>(cos(view.x),sin(view.x),0)
        let v = SIMD3<Double>(-u.y*sin(view.y),u.x*sin(view.y),-cos(view.y))
        return Canvas { context,size in
            func project(_ p:SIMD3<Double>) -> SIMD2<Double> { [simd_dot(u,p),simd_dot(v,p)] }
            var q = points.map(project)
            if let plate { q += plate.polygon.map { project(plate.point($0)) } }
            guard var low = q.first else { return }
            var high = low
            for p in q { low = simd_min(low,p); high = simd_max(high,p) }
            let scale = min((size.width-65)/max(1,high.x-low.x),(size.height-70)/max(1,high.y-low.y))
            func map(_ p:SIMD3<Double>) -> CGPoint {
                let r = (project(p)-(low+high)*0.5)*scale
                return CGPoint(x:size.width*0.5+r.x,y:size.height*0.5+r.y)
            }
            func render(_ cuts:[FrameMember.Cut], _ color:Color, _ width:CGFloat) {
                var line = Path()
                for cut in cuts {
                    line.move(to:map(cut.start.centerMM)); line.addLine(to:map(cut.end.centerMM))
                }
                context.stroke(line,with:.color(color),lineWidth:width)
            }
            render(existing,.cyan.opacity(0.72),3)
            render(proposed,.orange,5)
            if let plate {
                if focus.count == 3, focus.allSatisfy({ (1...points.count).contains($0) }) {
                    var guides = Path()
                    for end in focus.dropFirst() {
                        guides.move(to:map(points[focus[0]-1]))
                        guides.addLine(to:map(points[end-1]))
                    }
                    context.stroke(guides,with:.color(.white.opacity(0.65)),style:StrokeStyle(lineWidth:1,dash:[4,4]))
                }
                var platePath = Path()
                platePath.addLines(plate.polygon.map { map(plate.point($0)) })
                platePath.closeSubpath()
                if let h = plate.holeCenter {
                    platePath.addLines((0..<64).map { i -> CGPoint in
                        let a = Double(i) * .pi / 32
                        let delta = SIMD2<Double>(cos(a),sin(a)) * (plate.holeDiameter/2)
                        return map(plate.point(h+delta))
                    })
                    platePath.closeSubpath()
                }
                context.fill(platePath,with:.color(.orange.opacity(0.8)),style:FillStyle(eoFill:true))
                context.stroke(platePath,with:.color(.white),lineWidth:1)
            }
            let ink = Color(red:0.055,green:0.09,blue:0.13)
            let radius = points.count > 24 ? 2.8 : 4.0
            let centers = points.map(map)
            var taken = centers.map { CGRect(x:$0.x-4,y:$0.y-4,width:8,height:8) }
            for (i,c) in centers.enumerated() {
                let node = Path(ellipseIn:CGRect(x:c.x-radius,y:c.y-radius,width:radius*2,height:radius*2))
                context.fill(node,with:.color(focus.contains(i+1) ? .orange : .white))
                context.stroke(node,with:.color(ink),lineWidth:1)
            }
            // Label the current span first. Leave out crowded background labels
            // until the user rotates the view or selects the corresponding row.
            for selected in [true,false] {
                for (i,c) in centers.enumerated() where focus.contains(i+1) == selected {
                    let label = Text("\(i+1)").font(.caption.bold()).foregroundStyle(selected ? Color.orange : .white)
                    let offsets = [CGPoint(x:12,y:-11),CGPoint(x:12,y:11),CGPoint(x:-12,y:-11),CGPoint(x:-12,y:11)]
                    for (j,offset) in offsets.enumerated() {
                        let a = CGPoint(x:c.x+offset.x,y:c.y+offset.y)
                        let rect = CGRect(x:a.x-10,y:a.y-7,width:20,height:14)
                        if (!selected || j<3) && taken.contains(where:{ $0.intersects(rect) }) { continue }
                        context.fill(Path(roundedRect:rect,cornerRadius:4),with:.color(ink.opacity(0.9)))
                        context.draw(label,at:a)
                        taken.append(rect)
                        break
                    }
                }
            }
        }
        .background(LinearGradient(colors:[Color(red:0.055,green:0.09,blue:0.13),Color(red:0.09,green:0.16,blue:0.22)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:10))
        .overlay(alignment:.bottomLeading) {
            Label("Drag to orbit",systemImage:"rotate.3d").font(.caption).foregroundStyle(.white.opacity(0.8)).padding(8)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:2).updating($delta) { drag,value,_ in
            value = [drag.translation.width*0.009,drag.translation.height*0.009]
        }.onEnded { drag in
            angle += SIMD2<Double>(drag.translation.width*0.009,drag.translation.height*0.009)
        })
        .accessibilityLabel("Skeleton with \(points.count) stations and \(proposed.count) proposed members")
    }
}
