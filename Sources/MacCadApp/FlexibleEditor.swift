import MacCadCore
import MacCadSketch
import SwiftUI
import simd

extension SceneDocument {
    func flexibleReports(_ items: [FlexibleComponent], displayed: Bool = false) throws -> [FlexibleComponent.Report] {
        try FlexibleComponent.validate(items, bodies: Set(part.active.keys))
        var placements = part.assembly.placements
        if displayed {
            for (id, motion) in viewportMotion {
                let q = motion.angle == 0 ? AssemblyRigidPose.identity.rotation : simd_quatd(angle: motion.angle, axis: motion.axis)
                let preview = AssemblyRigidPose(rotation: q, translation: motion.pivot - q.act(motion.pivot) + motion.translation)
                placements[id] = preview.composed(with: placements[id] ?? .identity)
            }
        }
        let manifest = part.package.manifest
        let resolution = try manifest.parameterResolution(), names = manifest.parameterNamesByID
        return try items.map {
            try $0.resolved(using: resolution, names: names).evaluate(placements: placements).report
        }
    }

    func saveFlexible(_ items: [FlexibleComponent], at revision: UInt64) async throws {
        _ = try flexibleReports(items)
        var package = part.package
        package.manifest.flexibleComponents = items.isEmpty ? nil : items
        _ = try await evaluateMCPModel(at: revision) { history in try await history.prepare(package) }
    }
}

extension MacCadMCP {
    static let flexibleTool: Tool = {
        let anchor = modelingObject(["point": spatialPoint, "body": string, "pulleyMM": number,
                                     "xFormula": string, "yFormula": string, "zFormula": string], requiring: ["point"])
        let supports: Object = ["type":"array","items":anchor,"minItems":2,"maxItems":16]
        let item = modelingObject(["name": string, "kind": choice(FlexibleComponent.Kind.allCases.map(\.rawValue)),
            "anchors": supports, "radiusMM": number, "axis": spatialPoint, "widthMM": number, "coilMM": number,
            "turns": integer, "camberMM": number, "restMM": number, "rateNPerMM": number], requiring: ["name","kind","anchors"])
        let list: Object = ["type":"array","items":item,"maxItems":128]
        return tool("flexible_components", """
            Read flexible assembly components and solved reports. Pass displayed:true to include motion preview.
            Supply components to replace the list, [] to clear, preview:true for a dry run. All supports are
            authored XYZ points in mm. Omit body for a fixed point. Optional xFormula, yFormula and zFormula
            replace an anchor coordinate using named lengths or mm expressions such as wing_span / 2. Cable follows ordered supports, belt closes
            automatically. pulleyMM is a signed pitch radius (negative for reverse idlers). Use a common axis
            (default Z) perpendicular to the pulley plane. radiusMM sets wire radius or belt half thickness,
            widthMM sets belt width. Optional restMM and rateNPerMM give slack, extension, force and elastic energy.
            Spring uses two ends, coilMM radius and integer turns. Membrane uses four perimeter corners and
            optional signed camberMM. Display surfaces appear in Model, Studio, PNG and motion exports.
            """, ["revision": integer, "components": list, "preview": boolean, "displayed": boolean], requiring: ["revision"])
    }()

    func flexibleComponents(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let manifest = doc.part.package.manifest
        let proposed: [FlexibleComponent]? = try args.optional("components")
        if proposed != nil {
            try requireRevision(args, in: doc)
        } else {
            // Linkage playback counts as an active edit. Read the live supports
            // without touching the timeline or permitting a simultaneous save.
            let revision: UInt64 = try args.required("revision")
            guard revision == manifest.revision else { throw MCPFailure("Read the current model revision first.") }
        }
        let preview = try args.optional("preview") ?? false
        let displayed = try args.optional("displayed") ?? false
        guard !displayed || proposed == nil else { throw MCPFailure("Read the displayed pose separately from edits.") }
        let items = proposed ?? manifest.flexibleComponents ?? []
        var wire = try json(items) as? [Object] ?? []
        for i in wire.indices {
            guard var anchors = wire[i]["anchors"] as? [Object] else { continue }
            for j in anchors.indices {
                for key in ["xFormula","yFormula","zFormula"] {
                    if let formula = anchors[j][key] as? Object { anchors[j][key] = formula["text"] }
                }
            }
            wire[i]["anchors"] = anchors
        }
        var response: Object = ["components": wire, "preview": preview, "displayed": displayed]
        do {
            let reports = try doc.flexibleReports(items, displayed: displayed)
            response["reports"] = try json(reports)
            if proposed != nil, !preview {
                try await doc.saveFlexible(items, at: manifest.revision)
            }
        } catch {
            // Preserve a way to read and repair an invalid route after a joint moves.
            guard proposed == nil else { throw error }
            response["problem"] = error.localizedDescription
        }
        response["revision"] = doc.part.package.manifest.revision
        return response
    }
}

struct FlexibleEditor: View {
    typealias Flex = FlexibleComponent
    let document: SceneDocument
    private let revision: UInt64
    private let records: [BodyRecord]
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [Flex]
    @State private var selection: Int? = nil
    @State private var working = false
    @State private var message = ""

    init(document: SceneDocument) {
        self.document = document
        let manifest = document.part.package.manifest
        revision = manifest.revision
        records = manifest.bodies.filter { document.part.active[$0.id] != nil }
        let items = manifest.flexibleComponents ?? []
        _draft = State(initialValue: items)
        _selection = State(initialValue: items.indices.first)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Flexible Components", systemImage: "point.3.connected.trianglepath.dotted").font(.title2.bold())
                Spacer()
                Menu("Add Component", systemImage: "plus") {
                    ForEach(Flex.Kind.allCases, id: \.self) { kind in
                        Button(kind.rawValue.capitalized) { add(kind) }
                    }
                }.disabled(draft.count == 128)
            }
            HStack(spacing: 12) {
                List(draft.indices, id: \.self, selection: $selection) { index in
                    VStack(alignment: .leading) {
                        Text(draft[index].name).lineLimit(1)
                        Text(draft[index].kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                    }.tag(index)
                }.frame(width: 180)
                if let i = selection, draft.indices.contains(i) {
                    let item = draft[i]
                    let binding = Binding(get: { draft.indices.contains(i) ? draft[i] : item },
                                          set: { if draft.indices.contains(i) { draft[i] = $0 } })
                    FlexibleInspector(item: binding, records: records, part: document.part) {
                        draft.remove(at: i)
                        selection = draft.indices.first
                    }.id(i)
                } else {
                    ContentUnavailableView("Add a component", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                         description: Text("Attach a cable, belt, spring or linen panel to moving supports."))
                }
            }
            HStack {
                Text(message.isEmpty ? "Display surfaces follow assembly motion. They add no solid mass." : message)
                    .font(.caption).foregroundStyle(message.isEmpty ? Color.secondary : Color.orange)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    working = true
                    Task {
                        defer { working = false }
                        do { try await document.saveFlexible(draft, at: revision); dismiss() }
                        catch { message = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction)
            }
        }.disabled(working).padding(18).frame(width: 825, height: 570)
    }

    private func add(_ kind: Flex.Kind) {
        var index = draft.count + 1
        while draft.contains(where: { $0.name == "\(kind.rawValue.capitalized) \(index)" }) { index += 1 }
        let points: [Flex.Point] = kind == .membrane ? [.zero, [80,0,0], [80,50,0], [0,50,0]] : [.zero, [80,0,0]]
        let anchors = points.map { Flex.Anchor(point: $0, pulleyMM: kind == .belt ? 12 : nil) }
        var item = Flex(name: "\(kind.rawValue.capitalized) \(index)", kind: kind, anchors: anchors)
        if kind == .membrane { item.camberMM = 4 }
        draft.append(item)
        selection = draft.count - 1
    }
}

private struct FlexibleInspector: View {
    typealias Flex = FlexibleComponent
    @Binding var item: Flex
    let records: [BodyRecord]
    let part: PartEvaluation
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField("Name", text: $item.name).font(.headline)
                Button("Remove", systemImage: "trash", role: .destructive, action: remove)
            }
            let result = Result {
                let manifest = part.package.manifest
                let driven = try item.resolved(using: manifest.parameterResolution(), names: manifest.parameterNamesByID)
                return try driven.evaluate(placements: part.assembly.placements)
            }
            switch result {
            case .success(let shape):
                HStack {
                    FlexibleDiagram(shape: shape).frame(height: 114)
                    VStack(alignment: .leading) {
                        value("Length", shape.report.lengthMM, "mm")
                        value("Panel area", shape.report.areaMM2, "mm²")
                        value("Slack", shape.report.slackMM, "mm")
                        value("Extension", shape.report.extensionMM, "mm")
                        value("Force", shape.report.forceN, "N")
                        value("Energy", shape.report.energyJ, "J")
                    }.frame(width: 200).monospacedDigit().font(.callout)
                }
            case .failure(let error):
                Text(error.localizedDescription).foregroundStyle(.orange).frame(height: 114)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    controls
                    Text("Support points · authored XYZ in mm").font(.headline)
                    Text("Choose a body to follow its motion. Use the target to start from its center.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(item.anchors.indices, id: \.self) { i in anchorRow(i) }
                    if item.kind == .cable || item.kind == .belt {
                        Button("Add idler", systemImage: "plus.circle") {
                            let count = item.anchors.count
                            let a = item.anchors[count-2].point, b = item.anchors[count-1].point
                            item.anchors.insert(.init(point: (a+b)/2, pulleyMM: 6), at: count-1)
                        }.disabled(item.anchors.count == 16)
                        Text("P is the signed pulley radius in mm. Use a negative P for a reverse idler, zero for a cable guide.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private var controls: some View {
        if item.kind == .membrane {
            HStack { field("Camber (mm)", $item.camberMM, 0); Text("Order the corners around the perimeter.") }
        } else {
            HStack {
                field(item.kind == .belt ? "Half thickness" : "Wire radius", $item.radiusMM, 1)
                if item.kind == .belt { field("Width", $item.widthMM, 8) }
                if item.kind == .spring {
                    field("Coil radius", $item.coilMM, 6)
                    Stepper("\(item.turns ?? 8) turns", value: Binding(get: { item.turns ?? 8 }, set: { item.turns = $0 }), in: 1...60)
                }
            }
            if item.kind != .spring {
                HStack {
                    Text("Pulley axis")
                    ForEach(0..<3) { i in
                        number(Binding(get: { (item.axis ?? [0,0,1])[i] }, set: { v in
                            var axis = item.axis ?? [0,0,1]; axis[i] = v; item.axis = axis
                        }), label: ["X","Y","Z"][i])
                    }
                }
            }
            HStack {
                Toggle("Elastic load", isOn: Binding(get: { item.restMM != nil }, set: { enabled in
                    item.restMM = enabled ? ((try? item.evaluate(placements: part.assembly.placements).report.lengthMM) ?? 80) : nil
                    item.rateNPerMM = enabled ? 1 : nil
                }))
                if item.restMM != nil {
                    field("Rest (mm)", $item.restMM, 80)
                    field("N/mm", $item.rateNPerMM, 0)
                }
            }
        }
    }

    @ViewBuilder private func anchorRow(_ i: Int) -> some View {
        let anchor = item.anchors[i]
        let edit = Binding(get: { item.anchors.indices.contains(i) ? item.anchors[i] : anchor },
                           set: { if item.anchors.indices.contains(i) { item.anchors[i] = $0 } })
        let intermediate = i > 0 && i+1 < item.anchors.count
        let driven = Flex.Anchor.coordinates.contains { anchor[keyPath: $0] != nil }
        HStack(spacing: 4) {
            Picker("\(i+1)", selection: edit.body) {
                Text("Ground").tag(nil as CADID?)
                ForEach(records, id: \.id) { record in Text(record.name).tag(Optional(record.id)) }
            }.frame(width: 162)
            Button {
                if let id = anchor.body, let v = part.active[id], let bounds = part.componentBody(v)?.scene.properties {
                    edit.wrappedValue.point = (bounds.minimum + bounds.maximum) / 2
                }
            } label: { Image(systemName: "scope") }.disabled(anchor.body == nil).help("Use authored center")
            ForEach(0..<3) { k in
                number(Binding(get: { edit.wrappedValue.point[k] }, set: { edit.wrappedValue.point[k] = $0 }),
                       label: ["X","Y","Z"][k]).disabled(anchor[keyPath: Flex.Anchor.coordinates[k]] != nil)
            }
            if item.kind == .belt || (item.kind == .cable && intermediate) {
                field("P", edit.pulleyMM, 0)
                Button { item.anchors.remove(at: i) } label: { Image(systemName: "minus.circle") }
                    .disabled(item.anchors.count <= 2).help("Remove support")
            }
        }
        DisclosureGroup(driven ? "Driven coordinates" : "Drive from parameters") {
            HStack {
                ForEach(0..<3) { k in
                    let key = Flex.Anchor.coordinates[k]
                    let label = ["X","Y","Z"][k]
                    Text(label)
                    TextField("Formula in mm", text: Binding(get: {
                        edit.wrappedValue[keyPath:key]?.text ?? ""
                    }, set: { value in
                        if value.isEmpty { edit.wrappedValue[keyPath:key] = nil }
                        else if let f = try? ParameterFormula(value, unit:.mm, locale:.init(identifier:"en_US_POSIX")) {
                            edit.wrappedValue[keyPath:key] = f
                        }
                    })).accessibilityLabel("\(label) formula")
                }
            }
            Text("A formula such as span / 2 replaces the coordinate above. Clear it to detach.")
                .font(.caption).foregroundStyle(.secondary)
        }.font(.caption)
    }

    private func number(_ binding: Binding<Double>, label: String) -> some View {
        TextField(label, value: binding, format: .number.precision(.fractionLength(0...5))).frame(width: 65)
            .accessibilityLabel(label)
    }

    private func field(_ label: String, _ binding: Binding<Double?>, _ fallback: Double) -> some View {
        HStack(spacing: 4) {
            Text(label)
            number(Binding(get: { binding.wrappedValue ?? fallback }, set: { binding.wrappedValue = $0 }), label: label)
        }
    }

    @ViewBuilder private func value(_ label: String, _ value: Double?, _ unit: String) -> some View {
        if let value { LabeledContent(label) { Text("\(value, specifier: "%.3f") \(unit)") } }
    }
}

private struct FlexibleDiagram: View {
    let shape: FlexibleComponent.Shape

    var body: some View {
        Canvas { context, size in
            func project(_ p: SIMD3<Double>) -> SIMD2<Double> {
                [p.x - p.y * 0.55, -p.z + 0.38 * p.y + 0.21 * p.x]
            }
            let points = (shape.path + shape.nodes + shape.report.points).map(project)
            guard var low = points.first else { return }
            var high = low
            for p in points { low = simd_min(low,p); high = simd_max(high,p) }
            let scale = min((size.width - 16) / max(high.x-low.x, 0.01), (size.height - 16) / max(high.y-low.y, 0.01))
            func screen(_ p: SIMD3<Double>) -> CGPoint {
                let offset = (project(p) - (low + high) / 2) * scale
                return CGPoint(x: size.width/2 + offset.x, y: size.height/2 + offset.y)
            }
            var path = Path()
            path.addLines(shape.path.map(screen))
            if !shape.nodes.isEmpty {
                let n = FlexibleComponent.Shape.divisions
                for i in 0...n {
                    path.addLines((0...n).map { screen(shape.nodes[i*(n+1)+$0]) })
                    path.addLines((0...n).map { screen(shape.nodes[$0*(n+1)+i]) })
                }
            }
            context.stroke(path, with: .color(.cyan), lineWidth: shape.path.isEmpty ? 0.8 : 2)
            for point in shape.report.points {
                let p = screen(point)
                context.fill(Path(ellipseIn: CGRect(x:p.x-3,y:p.y-3,width:6,height:6)), with: .color(.orange))
            }
        }.background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
    }
}
