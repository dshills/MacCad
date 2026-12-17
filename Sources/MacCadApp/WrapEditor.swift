import MacCadCore
import MacCadSketch
import SwiftUI

struct WrapEdit: Identifiable, Equatable {
    enum Source: String, CaseIterable { case text = "Text", sketch = "Sketch", loops = "Outline" }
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

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        guard let f = part.package.manifest.features.first(where: { $0.id == id && $0.enabled }),
              case .localFace(let p) = f.parameters, let r = p.relief,
              let input = try? f.validatedLocalFaceInputs() else { return nil }
        var item = Self(version: input.target, key: input.key, id: id, editing: true,
                        loops: r.loops, angle: r.angle, offset: r.offset, rotation: r.rotation,
                        depth: abs(r.depth), raised: r.depth > 0)
        if let label = r.label { item.label = label }
        else if case .profile(let sketch)? = f.inputs.last { item.source = .sketch; item.sketch = sketch }
        else { item.source = .loops }
        return item
    }

    @MainActor func run(in doc: SceneDocument, revision: UInt64, preview: Bool) async throws -> (mesh: DisplayMesh, change: Double) {
        let part = doc.part
        guard doc.canStartFeature, !doc.isExporting, let stock = part.versions[version],
              (0.001...1000).contains(depth) else {
            throw MCPFailure("Select a current outside cylinder and enter a relief of 0.001 to 1000 mm.")
        }
        var package = part.package
        var inputs: [FeatureInput] = [.target(version), .face(version, key)]
        var relief = WrappedRelief(loops: loops, angle: angle, offset: offset, rotation: rotation, depth: raised ? depth : -depth)
        switch source {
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
            guard part.active[version.bodyId] == version else { throw MCPFailure("Refresh the cylinder selection.") }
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
        return tool("wrap", "Wrap on an uninterrupted external cylinder. Create with support and one of text, sketch (linked ID) or loops (closed XY outlines, omit repeating the first point). Positive depth in mm. Angle in degrees around axis, zero at projected +X (+Y for X axis), default -90. Offset in mm from mid-height. Rotation in degrees on developed surface. Edit with featureID in place of support. Preview without committing.",
                    ["revision": integer, "support": faceSelector, "featureID": string, "mode": choice(["emboss", "deboss"]),
                     "text": string, "font": string, "height": number, "sketch": string,
                     "loops": ["type": "array", "items": line, "minItems": 1, "maxItems": 128],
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
        let supplied = ["text", "sketch", "loops"].filter { args.values[$0] != nil }
        guard supplied.count == 1 || item.editing && supplied.isEmpty else { throw MCPFailure("Supply exactly one text, sketch or loops source.") }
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
        let preview = try args.optional("preview") ?? false
        let result = try await item.run(in: doc, revision: args.required("revision"), preview: preview)
        return ["revision": doc.part.package.manifest.revision, "featureID": item.id.description,
                "bodyID": item.version.bodyId.description, "mode": item.raised ? "emboss" : "deboss",
                "volumeChangeMM3": result.change, "preview": preview]
    }
}

extension SceneDocument {
    var wrapSelection: WrapEdit? {
        guard canStartFeature else { return nil }
        if picks.count == 1, let pick = picks.first, pick.kind == .face, part.active[pick.version.bodyId] == pick.version,
           let mesh = part.versions[pick.version]?.scene.mesh, let ordinal = mesh.faceOrdinal(for: pick.key),
           mesh.cylindricalFaceKeys.contains(ordinal), let key = mesh.faceReferences[ordinal] {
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

    private var sketches: [Feature] {
        document.part.package.manifest.features.prefix { $0.id != item.id }.filter { document.part.sketches[$0.id] != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Wrap on Cylinder", systemImage: "cylinder").font(.title2.bold())
            if let source = document.part.versions[item.version]?.scene.mesh {
                ReferencePlot(lines: InspectionLine.outline(source), overlay: preview.map(InspectionLine.outline) ?? [],
                              angle: item.angle * .pi / 180).frame(height: 172)
            }
            Form {
                Picker("Operation", selection: $item.raised) {
                    Text("Emboss").tag(true)
                    Text("Deboss").tag(false)
                }.pickerStyle(.segmented)
                Picker("Source", selection: $item.source) {
                    Text("Text").tag(WrapEdit.Source.text)
                    Text("Sketch").tag(WrapEdit.Source.sketch)
                    if item.editing && WrapEdit.existing(item.id, in: document.part)?.source == .loops {
                        Text("Outline").tag(WrapEdit.Source.loops)
                    }
                }
                if item.source == .text {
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
                field("Around axis (°)", $item.angle)
                field("From mid-height (mm)", $item.offset)
                field("Rotate outline (°)", $item.rotation)
            }.disabled(task != nil)
            Text(report.isEmpty ? "Wrap the sketch origin or text center at the chosen angle and height. Keep the outline between both rims." : report)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if task != nil { ProgressView().controlSize(.small) }
                Button("Preview") { run(true) }.disabled(task != nil)
                Button("Apply") { run(false) }.keyboardShortcut(.defaultAction).disabled(task != nil || preview == nil)
            }
        }.padding(20).frame(width: 480)
            .onAppear { revision = document.part.package.manifest.revision }
            .onDisappear { task?.cancel() }
            .onChange(of: item) { preview = nil; report = "" }
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        TextField(title, value: value, format: .number.precision(.fractionLength(0...5)))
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
