import MacCadCore
import MacCadSketch
import SwiftUI

struct WrapEdit: Identifiable, Equatable {
    enum Source: String, CaseIterable { case text = "Text", sketch = "Sketch", loops = "Outline", detail = "Detail" }
    let version: BodyVersion
    let key: String
    var id = CADID()
    var editing = false
    var source: Source = .text
    var sketch: CADID?
    var label = EngravingLabel(text: "MC", height: 4)
    var loops = [[Point2]]()
    var angle = -90.0, offset = 0.0, rotation = 0.0, depth = 0.25
    var raised = true
    var layout = WrappedRelief.Layout()
    var detail = WrappedRelief.Detail()

    var pattern: WrappedRelief.Layout.Pattern {
        get { layout.pattern ?? .init() }
        set { layout.pattern = newValue == .init() ? nil : newValue }
    }

    /// Keep the same row and column omitted as the row length changes.
    mutating func setCopies(_ copies: Int) {
        let old = layout.copies
        layout.copies = copies
        pattern.omitted = pattern.omitted.compactMap { cell in
            let column = (cell - 1) % old
            return column < copies ? (cell - 1) / old * copies + column + 1 : nil
        }
    }

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        guard let f = part.package.manifest.features.first(where: { $0.id == id && $0.enabled }),
              case .localFace(let p) = f.parameters, let r = p.relief,
              let input = try? f.validatedLocalFaceInputs() else { return nil }
        var item = Self(version: input.target, key: input.key, id: id, editing: true,
                        loops: r.loops, angle: r.angle, offset: r.offset, rotation: r.rotation,
                        depth: abs(r.depth), raised: r.depth > 0, layout: r.layout ?? .init())
        if let detail = r.detail { item.source = .detail; item.detail = detail }
        else if let label = r.label { item.label = label }
        else if case .profile(let sketch)? = f.inputs.last { item.source = .sketch; item.sketch = sketch }
        else { item.source = .loops }
        return item
    }

    @MainActor func run(in doc: SceneDocument, revision: UInt64, preview: Bool) async throws -> (mesh: DisplayMesh, change: Double) {
        let part = doc.part
        guard doc.canStartFeature, !doc.isExporting, let stock = part.versions[version],
              (0.001...1000).contains(depth) else {
            throw MCPFailure("Select an outside cylinder or cone and enter a relief of 0.001 to 1000 mm.")
        }
        var package = part.package
        var inputs: [FeatureInput] = [.target(version), .face(version, key)]
        var relief = WrappedRelief(loops: loops, angle: angle, offset: offset, rotation: rotation, depth: raised ? depth : -depth)
        relief.layout = layout == .init() ? nil : layout
        switch source {
        case .detail:
            relief.detail = detail
            relief.loops = [try detail.outline()]
        case .text:
            relief.label = label
            if !editing || Self.existing(id, in: part).flatMap({ $0.source == .text ? $0.label : nil }) != label || loops.isEmpty {
                let outline = try Engraving.outline(label, center: .zero).0
                relief.loops = try WrappedRelief.outlines(outline)
            }
        case .sketch:
            guard let sketch, let evaluated = part.sketches[sketch] else { throw MCPFailure("Choose a closed sketch.") }
            inputs.append(.profile(sketch))
            relief.loops = try WrappedRelief.outlines(evaluated.solution.sketch)
        case .loops: break
        }
        let parameters = Feature.Parameters.localFace(try LocalFaceParameters(operation: .wrap, relief: relief))
        if editing {
            guard let index = package.manifest.features.firstIndex(where: { $0.id == id }),
                  let existing = Self.existing(id, in: part), existing.version == version, existing.key == key else {
                throw MCPFailure("Refresh the selected Wrap.")
            }
            package.manifest.features[index].inputs = inputs
            package.manifest.features[index].parameters = parameters
        } else {
            guard part.active[version.bodyId] == version else { throw MCPFailure("Refresh the wall selection.") }
            let owner = package.manifest.componentOwner(ofFeature: version.featureId)
            package.manifest.features.append(Feature(parameters, inputs: inputs, id: id, componentID: owner))
        }
        let output = BodyVersion(version.bodyId, id)
        let result = try await doc.evaluateMCPModel(at: revision, selection: id, preview: preview) { history in
            let candidate = try await history.prepare(package, editing: id)
            guard candidate.result.versions[output] != nil else { throw MCPFailure("Wrap did not produce a solid.") }
            return candidate
        }
        guard let body = result.versions[output] else { throw MCPFailure("The wrapped solid is unavailable.") }
        return (body.scene.mesh, body.scene.properties.volume - stock.scene.properties.volume)
    }
}

extension MacCadMCP {
    static var wrapTool: Tool {
        let point: Object = ["type": "array", "items": number, "minItems": 2, "maxItems": 2]
        let line: Object = ["type": "array", "items": point, "minItems": 3, "maxItems": 1024]
        let detail = modelingObject(["kind":choice(WrappedRelief.Detail.Kind.self),"width":number,"length":number,
                                     "majorEvery":integer,"minorRatio":number], requiring:["kind","width","length"])
        return tool("wrap", "Wrap on an uninterrupted outside cylinder, cone or frustum. Create with support and one of text, sketch (linked ID), loops (closed XY outlines, omit repeating the first point), or detail (width and length in mm). For detail kind scale, tick 1 and every majorEvery (default 5) after it are full length, the rest use minorRatio (default 0.55). Use copies for total ticks. Choose diamond and staggered rows for a raised knurl. Positive depth in mm. Angle in degrees around axis, zero at projected +X (+Y for X axis), default -90. Offset in mm from mid-height. Width follows the circumference at the anchor. Height follows the slant. Set normalDepth for wall-normal instead of radial depth. Rotation in degrees after mirroring and alignment. Set scale (0.001 to 1000), copies per row, reverseAxis and zeroReference (projected axis). Origin preserves authored sketch coordinates, other alignments center vertically. Set rows with signed axial rowStep (mm, centered on offset), cumulative rowPhase and outline rowRotation (degrees). Stagger shifts alternate rows half a pitch. Use signed pitchDegrees for partial arcs, fullTurn:true to reset. Omit cells by 1-based row-major index in omitted. Up to 120 cells, 1,024 source vertices or 2,048 after repetition. Inspect with featureID alone. Send changes alongside featureID to edit. Preview without committing.",
                    ["revision": integer, "support": faceSelector, "featureID": string, "mode": choice(["emboss", "deboss"]),
                     "text": string, "font": string, "height": number, "sketch": string, "detail":detail,
                     "loops": ["type": "array", "items": line, "minItems": 1, "maxItems": 128],
                     "zeroReference": choice(["automatic", "x", "y", "z"]), "reverseAxis": boolean, "normalDepth": boolean,
                     "alignment": choice(["origin", "left", "center", "right"]), "scale": number, "mirrored": boolean, "copies": integer,
                     "rows": integer, "rowStep": number, "rowPhase": number, "rowRotation": number, "stagger": boolean,
                     "pitchDegrees": number, "fullTurn": boolean, "omitted": ["type": "array", "items": integer, "maxItems": 119],
                     "angle": number, "offset": number, "rotation": number, "depth": number, "preview": boolean],
                    requiring: ["revision"])
    }

    func wrap(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        var item: WrapEdit
        if let id: CADID = try args.optional("featureID") {
            guard args.values["support"] == nil, let existing = WrapEdit.existing(id, in: doc.part) else {
                throw MCPFailure("Choose an active Wrap feature without a new support.")
            }
            item = existing
        } else {
            let face = try supportFace(Arguments(values: args.object("support")), in: doc.part, shellMethod: .offset)
            item = WrapEdit(version: face.body.version, key: face.key)
        }
        let supplied = ["text", "sketch", "loops", "detail"].filter { args.values[$0] != nil }
        guard supplied.count == 1 || item.editing && supplied.isEmpty else { throw MCPFailure("Supply exactly one text, sketch, loops or detail source.") }
        if let detail: WrappedRelief.Detail = try args.optional("detail") { item.detail = detail; item.source = .detail }
        if let text: String = try args.optional("text") { item.label.text = text; item.source = .text }
        if let sketch: CADID = try args.optional("sketch") { item.sketch = sketch; item.source = .sketch }
        if let loops: [[Point2]] = try args.optional("loops") { item.loops = loops; item.source = .loops }
        guard item.source == .text || (args.values["font"] == nil && args.values["height"] == nil) else {
            throw MCPFailure("Only text takes font and height.")
        }
        item.label.font = try args.optional("font") ?? item.label.font
        item.label.height = try args.optional("height") ?? item.label.height
        if let mode: String = try args.optional("mode") { item.raised = mode == "emboss" }
        item.angle = try args.optional("angle") ?? item.angle
        item.rotation = try args.optional("rotation") ?? item.rotation
        item.offset = try args.optional("offset") ?? item.offset
        item.depth = try args.optional("depth") ?? item.depth
        item.layout.zeroReference = try args.optional("zeroReference") ?? item.layout.zeroReference
        item.layout.reverseAxis = try args.optional("reverseAxis") ?? item.layout.reverseAxis
        item.layout.normalDepth = try args.optional("normalDepth") ?? item.layout.normalDepth
        item.layout.alignment = try args.optional("alignment") ?? item.layout.alignment
        item.layout.scale = try args.optional("scale") ?? item.layout.scale
        item.layout.mirrored = try args.optional("mirrored") ?? item.layout.mirrored
        item.layout.copies = try args.optional("copies") ?? item.layout.copies
        var pattern = item.pattern
        pattern.rows = try args.optional("rows") ?? pattern.rows
        pattern.rowStep = try args.optional("rowStep") ?? pattern.rowStep
        pattern.rowPhase = try args.optional("rowPhase") ?? pattern.rowPhase
        pattern.rowRotation = try args.optional("rowRotation") ?? pattern.rowRotation
        pattern.stagger = try args.optional("stagger") ?? pattern.stagger
        pattern.omitted = try args.optional("omitted") ?? pattern.omitted
        let pitch: Double? = try args.optional("pitchDegrees")
        if let full: Bool = try args.optional("fullTurn") {
            guard full == (pitch == nil) else { throw MCPFailure("Use fullTurn with no pitch, or provide a custom pitchDegrees.") }
            pattern.pitchDegrees = pitch
        } else if let pitch { pattern.pitchDegrees = pitch }
        item.pattern = pattern
        let preview = try args.optional("preview") ?? false
        let change: Double
        if item.editing && args.values.keys.allSatisfy({ ["featureID", "document", "revision"].contains($0) }) {
            guard let output = doc.part.versions[BodyVersion(item.version.bodyId, item.id)],
                  let stock = doc.part.versions[item.version] else { throw MCPFailure("The wrapped solid is unavailable.") }
            change = output.scene.properties.volume - stock.scene.properties.volume
        } else {
            change = try await item.run(in: doc, revision: args.required("revision"), preview: preview).change
        }
        var result: Object = ["revision": doc.part.package.manifest.revision, "featureID": item.id.description,
                "bodyID": item.version.bodyId.description, "mode": item.raised ? "emboss" : "deboss",
                "scale": item.layout.scale, "alignment": item.layout.alignment.rawValue, "mirrored": item.layout.mirrored,
                "copies": item.layout.copies, "pitchDegrees": item.layout.pitchDegrees, "fullTurn": pattern.pitchDegrees == nil,
                "rows": pattern.rows, "rowStep": pattern.rowStep, "rowPhase": pattern.rowPhase, "rowRotation": pattern.rowRotation,
                "stagger": pattern.stagger, "omitted": pattern.omitted, "instanceCount": item.layout.instanceCount,
                "zeroReference": item.layout.zeroReference.rawValue, "reverseAxis": item.layout.reverseAxis,
                "normalDepth": item.layout.normalDepth, "offset": item.offset, "angle": item.angle, "rotation": item.rotation,
                "depth": item.depth, "volumeChangeMM3": change, "preview": preview]
        if item.source == .detail { result["detail"] = try json(item.detail) }
        return result
    }
}

extension SceneDocument {
    var wrapSelection: WrapEdit? {
        guard canStartFeature else { return nil }
        if picks.count == 1, let pick = picks.first, pick.kind == .face, part.active[pick.version.bodyId] == pick.version,
           let mesh = part.versions[pick.version]?.scene.mesh, let ordinal = mesh.faceOrdinal(for: pick.key),
           (mesh.cylindricalFaceKeys.contains(ordinal) || mesh.conicalFaceKeys.contains(ordinal)), let key = mesh.faceReferences[ordinal] {
            return WrapEdit(version: pick.version, key: key)
        }
        return selectedFeature.flatMap { WrapEdit.existing($0, in: part) }
    }
}

struct WrapEditor: View {
    @ObservedObject var document: SceneDocument
    @State var item: WrapEdit
    @Environment(\.dismiss) private var dismiss
    @State private var revision: UInt64?
    @State private var task: Task<Void, Never>?
    @State private var report = ""
    @State private var preview: DisplayMesh?

    @State private var orbit = 0.0
    @State private var top = false
    @State private var patternTab = false

    private var sketches: [Feature] {
        document.part.package.manifest.features.prefix { $0.id != item.id }.filter { document.part.sketches[$0.id] != nil }
    }

    private var sourceControls: some View {
        Form {
            Picker("Operation", selection: $item.raised) {
                Text("Emboss").tag(true)
                Text("Deboss").tag(false)
            }.pickerStyle(.segmented)
            Picker("Source", selection: $item.source) {
                Text("Text").tag(WrapEdit.Source.text)
                Text("Detail").tag(WrapEdit.Source.detail)
                Text("Sketch").tag(WrapEdit.Source.sketch)
                if item.editing && WrapEdit.existing(item.id, in: document.part)?.source == .loops {
                    Text("Outline").tag(WrapEdit.Source.loops)
                }
            }
            if item.source == .detail {
                CasePicker("Motif", selection:$item.detail.kind) { kind in
                    switch kind {
                    case .scale: "Graduated scale"
                    case .diamond: "Diamond knurl"
                    case .flute: "Flute"
                    case .chevron: "Chevron"
                    case .lozenge: "Star"
                    }
                }.onChange(of:item.detail.kind) { _,kind in
                    if kind != .scale { item.detail.majorEvery=nil; item.detail.minorRatio=nil }
                }
                field("Width (mm)", $item.detail.width)
                field("Length (mm)", $item.detail.length)
                if item.detail.kind == .scale {
                    Stepper("Major every \(item.detail.majorEvery ?? 5)", value:.optional($item.detail.majorEvery, default:5),in:2...120)
                    field("Minor fraction", .optional($item.detail.minorRatio,default:0.55))
                }
                Button("Set up pattern") {
                    item.layout.copies = item.detail.kind == .scale ? 60 : 24
                    item.pattern = .init()
                    if item.detail.kind == .diamond {
                        item.raised = true
                        item.pattern.rows = 3
                        item.pattern.rowStep = item.detail.length*0.65
                        item.pattern.stagger = true
                    } else { item.raised = false }
                    patternTab = true
                }
            } else if item.source == .text {
                TextField("Inscription", text: $item.label.text)
                Picker("Typeface", selection: $item.label.font) {
                    ForEach(Array(Set(["Helvetica-Bold", "AvenirNext-DemiBold", "Menlo-Bold", "TimesNewRomanPSMT", item.label.font])).sorted(), id: \.self) { Text($0).tag($0) }
                }
                field("Cap height (mm)", $item.label.height)
            } else if item.source == .sketch {
                Picker("Link outline", selection: $item.sketch) {
                    Text("Choose a closed sketch").tag(CADID?.none)
                    ForEach(sketches) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            field("Depth (mm)", $item.depth)
            Toggle("Measure depth normal to wall", isOn: $item.layout.normalDepth)
            field("Scale", $item.layout.scale)
            Toggle("Mirror horizontally", isOn: $item.layout.mirrored)
        }
    }

    private var placementControls: some View {
        Form {
            CasePicker("Anchor", selection: $item.layout.alignment) { $0.rawValue.capitalized }
            CasePicker("Zero direction", selection: $item.layout.zeroReference) {
                $0 == .automatic ? "Automatic" : "+" + $0.rawValue.uppercased()
            }
            Toggle("Reverse axis", isOn: $item.layout.reverseAxis)
            field("Around axis (°)", $item.angle)
            field("From mid-height (mm)", $item.offset)
            field("Rotate outline (°)", $item.rotation)
            Button("Pattern · \(item.layout.instanceCount) placed", systemImage: "circle.grid.3x3") { patternTab = true }
        }
    }

    private var patternControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Form {
                Stepper("Copies per row  \(item.layout.copies)", value: .map($item, get: { $0.layout.copies }, set: { $0.setCopies($1) }),
                        in: 1...(120 / item.pattern.rows))
                Stepper("Rows  \(item.pattern.rows)", value: $item.pattern.rows, in: 1...(120 / item.layout.copies))
                Toggle("Full turn", isOn: .map($item, get: { $0.pattern.pitchDegrees == nil },
                                               set: { $0.pattern.pitchDegrees = $1 ? nil : $0.layout.pitchDegrees }))
                if item.pattern.pitchDegrees != nil {
                    field("Pitch (°)", .map($item, get: { $0.layout.pitchDegrees }, set: { $0.pattern.pitchDegrees = $1 }))
                }
                if item.pattern.rows > 1 {
                    field("Axial step (mm)", $item.pattern.rowStep)
                    field("Phase per row (°)", $item.pattern.rowPhase)
                    field("Rotate per row (°)", $item.pattern.rowRotation)
                    Toggle("Stagger alternate rows", isOn: $item.pattern.stagger)
                }
            }
            HStack {
                Text(String(format: "%d placed · %.4g° pitch", item.layout.instanceCount, item.layout.pitchDegrees))
                Spacer()
                Button("Restore all") { item.pattern.omitted = [] }.disabled(item.pattern.omitted.isEmpty)
            }.font(.caption)
            if item.layout.cellCount > 1 {
                ScrollView([.horizontal, .vertical]) {
                    VStack(spacing: 3) {
                        ForEach(0..<item.pattern.rows, id: \.self) { row in
                            HStack(spacing: 3) {
                                ForEach(0..<item.layout.copies, id: \.self) { column in
                                    patternCell(1 + row * item.layout.copies + column)
                                }
                            }
                        }
                    }.padding(3)
                }.frame(height: min(86, 12 + 24 * CGFloat(item.pattern.rows)))
            }
        }.onChange(of: item.layout.cellCount) {
            let count = item.layout.cellCount
            item.pattern.omitted.removeAll { $0 > count }
        }
    }

    private func patternCell(_ cell: Int) -> some View {
        let omitted = item.pattern.omitted.contains(cell)
        return Button {
            if omitted { item.pattern.omitted.removeAll { $0 == cell } }
            else { item.pattern.omitted.append(cell) }
        } label: {
            Text(String(cell)).monospacedDigit().font(.caption).strikethrough(omitted)
                .frame(width: 28, height: 21)
                .background(omitted ? Color.secondary.opacity(0.08) : Color.accentColor.opacity(0.24), in: RoundedRectangle(cornerRadius: 4))
        }.buttonStyle(.plain).help(omitted ? "Restore cell \(cell)" : "Omit cell \(cell)")
            .accessibilityLabel(omitted ? "Restore cell \(cell)" : "Omit cell \(cell)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Wrap on Cylinder or Cone", systemImage: "cylinder").font(.title2.bold())
                Spacer()
                Slider(value: $orbit, in: -180...180).frame(width: 110).help("Orbit the preview")
                Toggle("Top", isOn: $top).toggleStyle(.button)
            }
            if let source = document.part.versions[item.version]?.scene.mesh {
                ReferencePlot(lines: InspectionLine.outline(source), overlay: preview.map(InspectionLine.outline) ?? [],
                              angle: (item.angle + orbit) * .pi / 180, top: top).frame(height: 156)
            }
            HStack(alignment: .top, spacing: 18) {
                sourceControls.frame(maxWidth: .infinity)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Settings", selection: $patternTab) {
                        Text("Placement").tag(false)
                        Text("Pattern").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                    if patternTab { patternControls } else { placementControls }
                }.frame(maxWidth: .infinity)
            }.fixedSize(horizontal: false, vertical: true).disabled(task != nil)
            EditorStatusFooter(busy: task != nil, status: report.isEmpty ? hint : report, confirmDisabled: preview == nil,
                               onCancel: { task?.cancel(); dismiss() }, onPreview: { run(true) }, onConfirm: { run(false) })
        }.padding(20).frame(width: 706)
            .onAppear { revision = document.part.package.manifest.revision }
            .onDisappear { task?.cancel() }
            .onChange(of: item) { preview = nil; report = "" }
    }

    private var hint: String {
        patternTab
            ? "Rows center on the axial offset. Phase advances around the wall. Rotation turns the outline. Click a cell to omit or restore it."
            : "Offset follows the axis. Height follows the wall. Width is measured around the anchor. Use Pattern to repeat the outline."
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        TextField(title, value: value, format: .number.precision(.fractionLength(0...5))).monospacedDigit()
    }

    private func run(_ checking: Bool) {
        guard let revision else { return }
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let result = try await item.run(in: document, revision: revision, preview: checking)
                if !checking { dismiss(); return }
                preview = result.mesh
                report = String(format: "Wrapped volume change  %+.4g mm³", result.change)
            } catch { preview = nil; report = error.localizedDescription }
        }
    }
}
