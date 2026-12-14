import CoreText
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

/// Both interfaces use the same face support, outline, history transaction and
/// volume check. The sketch and its cut retain their identities across edits.
struct Engraving {
    let version: BodyVersion
    let face: String
    var label = EngravingLabel(text: "MC-01")
    var depth = 0.25
    var sketchID: CADID?
    var cutID: CADID?

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        let features = part.package.manifest.features
        guard let i = features.indices.first(where: { i in
            i + 1 < features.count && (features[i].id == id || features[i+1].id == id)
                && { if case .sketch(let p) = features[i].parameters { return p.engraving != nil }; return false }()
        }), case .sketch(let p) = features[i].parameters, let label = p.engraving,
              case .face(let version, let face) = features[i].inputs.first,
              features[i+1].inputs == [.profile(features[i].id), .target(version)],
              case .extrude(let cut) = features[i+1].parameters, cut.mode == .cut,
              cut.extent == .distance, cut.pattern == nil, cut.direction == .reverse,
              features[i+1].expressions.isEmpty else { return nil }
        return Self(version: version, face: face, label: label, depth: cut.distance,
                    sketchID: features[i].id, cutID: features[i+1].id)
    }

    static func outline(_ label: EngravingLabel, center: Point2) throws -> (SketchDraft, Double) {
        try label.validate()
        let font = CTFontCreateWithName(label.font as CFString, 100, nil)
        guard CTFontCopyPostScriptName(font) as String == label.font, CTFontGetCapHeight(font) > 0 else {
            throw SketchError.invalid("The font \(label.font) is unavailable. Choose a replacement before regenerating the lettering.")
        }
        let characters = Array(label.text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count) else {
            throw SketchError.invalid("The chosen font cannot draw every character.")
        }
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
        let path = CGMutablePath()
        var x = 0.0
        for (i, glyph) in glyphs.enumerated() {
            if let shape = CTFontCreatePathForGlyph(font, glyph, nil) {
                path.addPath(shape, transform: .init(translationX: x, y: 0))
            } else if characters[i] != 32 { throw SketchError.invalid("Choose a font with printable outlines.") }
            x += advances[i].width
        }
        let bounds = path.boundingBoxOfPath
        let scale = label.height / CTFontGetCapHeight(font)
        let radians = label.angle * .pi / 180
        let c = cos(radians), s = sin(radians)
        var entities: [SketchEntity] = []
        var area = 0.0, first = Point2.zero, last = Point2.zero
        func segment(to next: Point2) {
            guard simd_distance(last, next) > 1e-7 else { return }
            let a = last - center, b = next - center
            area += a.x * b.y - a.y * b.x
            entities.append(SketchEntity(.line(last, next)))
            last = next
        }
        let flat = path.flattened(threshold: min(0.55, 0.025 / scale))
        flat.applyWithBlock { element in
            let e = element.pointee
            if e.type == .closeSubpath { segment(to: first); return }
            let p = e.points[0]
            let u = (p.x - bounds.midX) * scale, v = (p.y - bounds.midY) * scale
            let q = center + Point2(label.offsetX + c * u - s * v, label.offsetY + s * u + c * v)
            if e.type == .moveToPoint { last = q; first = q }
            else if e.type == .addLineToPoint { segment(to: q) }
        }
        guard (3...1024).contains(entities.count), abs(area) > 1e-7 else {
            throw SketchError.invalid("Choose a shorter inscription or simpler font with up to 1,024 outline segments.")
        }
        return (SketchDraft(entities: entities, coordinateSpace: .planarFace), abs(area) * 0.5)
    }

    @MainActor
    func run(in document: SceneDocument, revision: UInt64, preview: Bool) async throws -> (CADID, CADID, Double) {
        let part = document.part
        guard document.canStartFeature, !document.isExporting, part.package.manifest.revision == revision,
              let body = part.versions[version], (0.001...1000).contains(depth) else {
            throw SketchError.invalid("Choose a current planar face and a depth of 0.001–1000 mm.")
        }
        let frame = try await document.geometry.frame(of: face, on: body.scene.solid)
        let origin = try await document.geometry.planarFaceCentroid(of: face, on: body.scene.solid).centroid - frame.origin
        let (draft, area) = try Self.outline(label, center: Point2(simd_dot(origin, frame.xDirection), simd_dot(origin, frame.yDirection)))
        var parameters = SketchParameters(frame: frame, draft: draft)
        parameters.engraving = label
        var package = part.package
        let owner = package.manifest.features.first { $0.id == version.featureId }?.componentID
        let sketch = sketchID ?? CADID(), cut = cutID ?? CADID()
        if let sketchID, let i = package.manifest.features.firstIndex(where: { $0.id == sketchID }),
           Self.existing(sketchID, in: part)?.cutID == cutID, case .extrude(var extrusion) = package.manifest.features[i+1].parameters {
            package.manifest.features[i].parameters = .sketch(parameters)
            extrusion.distance = depth
            package.manifest.features[i+1].parameters = .extrude(extrusion)
        } else {
            guard sketchID == nil, part.active[version.bodyId] == version else { throw SketchError.invalid("Refresh the selected engraving.") }
            package.manifest.features.append(Feature(.sketch(parameters), inputs: [.face(version, face)],
                name: "Lettering", id: sketch, componentID: owner))
            let extrusion = ExtrudeParameters(distance: depth, direction: .reverse, mode: .cut)
            package.manifest.features.append(Feature(.extrude(extrusion), inputs: [.profile(sketch), .target(version)],
                name: "Engrave", id: cut, componentID: owner))
        }
        let expected = area * depth
        try await document.evaluateMCPModel(at: revision, selection: cut, preview: preview) { history in
            let candidate = try await history.prepare(package, editing: cut)
            guard let result = candidate.result.versions[BodyVersion(version.bodyId, cut)]?.scene.properties,
                  result.solidCount == 1, abs((body.scene.properties.volume - result.volume) - expected) <= max(0.000001, expected * 0.00001) else {
                throw SketchError.invalid("The lettering must fit completely on the face. Reduce its height or depth, or move it away from an edge or opening.")
            }
            return candidate
        }
        return (sketch, cut, expected)
    }
}

extension MacCadMCP {
    static let engravingTool = tool("engrave", "Create a face engraving with support and text, or edit by engravingID. Height, depth and offsets from face centroid in mm. Angle in degrees. Use a PostScript font name. Preview does not commit.",
        ["revision": integer, "support": faceSelector, "engravingID": string, "text": string, "font": string,
         "height": number, "depth": number, "offsetX": number, "offsetY": number, "angle": number, "preview": boolean],
        requiring: ["revision"])

    func engrave(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        var item: Engraving
        if let id: CADID = try args.optional("engravingID") {
            guard args.values["support"] == nil, let found = Engraving.existing(id, in: doc.part) else {
                throw MCPFailure("Choose an editable engraving ID without a new support.")
            }
            item = found
        } else {
            let face = try planarFace(Arguments(values: args.object("support")), in: doc.part)
            item = Engraving(version: face.body.version, face: face.key)
            item.label.text = try args.required("text")
        }
        item.label.text = try args.optional("text") ?? item.label.text
        item.label.font = try args.optional("font") ?? item.label.font
        item.label.height = try args.optional("height") ?? item.label.height
        item.label.angle = try args.optional("angle") ?? item.label.angle
        item.label.offsetX = try args.optional("offsetX") ?? item.label.offsetX
        item.label.offsetY = try args.optional("offsetY") ?? item.label.offsetY
        item.depth = try args.optional("depth") ?? item.depth
        let preview: Bool = try args.optional("preview") ?? false
        let (sketch, cut, volume) = try await item.run(in: doc, revision: args.required("revision"), preview: preview)
        return ["revision": doc.part.package.manifest.revision, "sketchID": sketch.description,
                "engravingID": cut.description, "label": try json(item.label), "depth": item.depth,
                "removedMM3": volume, "preview": preview]
    }
}

extension SceneDocument {
    var selectedEngraving: Engraving? { selectedFeature.flatMap { Engraving.existing($0, in: part) } }

    func beginEngraving(edit: Bool = false) {
        guard canStartFeature else { return }
        if !edit, let pick = planarSupport {
            engravingEditor = Engraving(version: pick.version, face: pick.key)
        } else { engravingEditor = selectedEngraving }
    }
}

extension Engraving: Identifiable {
    var id: CADID { sketchID ?? version.featureId }
}

struct EngravingSheet: View {
    @ObservedObject var document: SceneDocument
    @State var item: Engraving
    @Environment(\.dismiss) private var dismiss
    @State private var status = ""
    @State private var operation: Task<Void, Never>?
    @State private var revision: UInt64?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Engrave Text", systemImage: "character.cursor.ibeam").font(.title2.bold())
            Text(item.label.text).font(.custom(item.label.font, size: 40)).lineLimit(1).minimumScaleFactor(0.2)
                .frame(maxWidth: .infinity, minHeight: 72).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Form {
                TextField("Inscription", text: $item.label.text)
                Picker("Typeface", selection: $item.label.font) {
                    ForEach(Array(Set(["Helvetica-Bold", "AvenirNext-DemiBold", "Menlo-Bold", "TimesNewRomanPSMT", item.label.font])).sorted(), id: \.self) { Text($0).tag($0) }
                }
                field("Cap height (mm)", $item.label.height)
                field("Depth (mm)", $item.depth)
                field("Horizontal offset (mm)", $item.label.offsetX)
                field("Vertical offset (mm)", $item.label.offsetY)
                field("Rotation (°)", $item.label.angle)
            }.disabled(operation != nil)
            Text("Centered on the face. Offsets follow its local sketch axes.").foregroundStyle(.secondary)
            if !status.isEmpty { Text(status).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel") { operation?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Check Fit") { run(preview: true) }.disabled(operation != nil)
                Button("Engrave") { run(preview: false) }.buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(operation != nil)
            }
        }.padding(20).frame(width: 430)
            .onAppear { revision = document.part.package.manifest.revision }
            .onDisappear { operation?.cancel() }
            .onChange(of: item.label) { status = "" }
            .onChange(of: item.depth) { status = "" }
    }

    private func field(_ name: String, _ value: Binding<Double>) -> some View {
        TextField(name, value: value, format: .number.precision(.fractionLength(0...4)))
    }

    private func run(preview: Bool) {
        guard let revision else { return }
        status = "Checking the outline…"
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                let (_, _, volume) = try await item.run(in: document, revision: revision, preview: preview)
                if preview { status = String(format: "Fits · %.4g mm³ removed", volume) }
                else { dismiss() }
            } catch { status = error.localizedDescription }
        }
    }
}
