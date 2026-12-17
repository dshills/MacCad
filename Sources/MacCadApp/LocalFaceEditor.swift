import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct LocalFaceEdit: Identifiable {
    let id: CADID
    let version: BodyVersion
    let key: String
    var operation: LocalFaceParameters.Operation
    let editing: Bool
    var distance: Double?
    var additional: [String] = []
    var reference: BodyVersion?
    var diameter: Double?
    var tilt: LocalFaceParameters.Tilt?
    var editable: Bool { [.move, .replace, .diameter, .tilt].contains(operation) }
    var options: [LocalFaceParameters.Operation] {
        guard !editing else { return [operation] }
        switch operation {
        case .diameter: return [.diameter, .heal, .remove]
        case .move: return [.move, .tilt, .remove]
        case .replace where reference == version: return [.replace, .remove]
        default: return [operation]
        }
    }
    var menuTitle: String {
        switch operation {
        case .diameter: "Change Diameter, Heal Hole or Delete…"
        case .move: "Move, Tilt or Delete Face…"
        default: options.count > 1 ? operation.title + " or Delete and Heal…" : operation.title + "…"
        }
    }

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        guard let feature = part.package.manifest.features.first(where: { $0.id == id && $0.enabled }),
              case .localFace(let p) = feature.parameters, p.operation != .wrap, let input = try? feature.validatedLocalFaceInputs() else { return nil }
        return Self(id: id, version: input.target, key: input.key, operation: p.operation, editing: true, distance: p.distance,
                    additional: input.additional, reference: input.reference, diameter: p.diameter, tilt: p.tilt)
    }

    /// Freeze the exact repair set in history so later topology changes cannot
    /// silently remove a new shoulder that was never part of this preview.
    @MainActor func includingConnectedBore(in document: SceneDocument) async throws -> Self {
        guard operation == .remove, !editing, additional.isEmpty,
              let stock = document.part.versions[version] else {
            throw MCPFailure("Use connectedBore with one cylinder and operation remove.")
        }
        let ordinals = try await document.geometry.connectedBoreFaces(of: stock.scene.solid, wall: key)
        let mesh = stock.scene.mesh
        guard let source = mesh.faceOrdinal(for: key), ordinals.contains(source) else {
            throw MCPFailure("Refresh the selected bore face.")
        }
        var edit = self
        edit.additional = try ordinals.filter { $0 != source }.map { ordinal in
            guard let name = mesh.faceReferences[ordinal] else { throw MCPFailure("A connected bore face is ambiguous.") }
            return mesh.preferredFaceReference(name)
        }
        return edit
    }

    @MainActor func run(in document: SceneDocument, revision: UInt64, preview: Bool) async throws -> (body: EvaluatedBody, change: Double) {
        let part = document.part
        guard document.canStartFeature, !document.isExporting, let stock = part.versions[version] else {
            throw MCPFailure("Finish the current operation and select the face again.")
        }
        let params = Feature.Parameters.localFace(try .init(operation: operation, distance: distance, diameter: diameter, tilt: tilt))
        var package = part.package
        if editing {
            guard let index = package.manifest.features.firstIndex(where: { $0.id == id }),
                  let previous = Self.existing(id, in: part), previous.version == version, previous.key == key,
                  previous.operation == operation, previous.additional == additional, previous.reference == reference else { throw MCPFailure("The selected local edit changed. Refresh it.") }
            package.manifest.features[index].parameters = params
        } else {
            guard part.active[version.bodyId] == version else { throw MCPFailure("Select a current face.") }
            let owner = package.manifest.features.first { $0.id == version.featureId }?.componentID
            let others = additional.map { FeatureInput.face(reference ?? version, $0) }
            package.manifest.features.append(Feature(params, inputs: [.target(version), .face(version, key)] + others,
                                                     id: id, componentID: owner))
        }
        let output = BodyVersion(version.bodyId, id)
        let evaluation = try await document.evaluateMCPModel(at: revision, selection: id, preview: preview) { history in
            let candidate = try await history.prepare(package, editing: id)
            guard candidate.result.versions[output] != nil else { throw MCPFailure("The edit did not produce a solid.") }
            return candidate
        }
        guard let body = evaluation.versions[output] else { throw MCPFailure("The edited solid is unavailable.") }
        return (body, body.scene.properties.volume - stock.scene.properties.volume)
    }
}

extension SceneDocument {
    var selectedLocalEdit: LocalFaceEdit? { selectedFeature.flatMap { LocalFaceEdit.existing($0, in: part) } }
    var localFaceSelection: LocalFaceEdit? {
        guard (1...32).contains(picks.count), let first = picks.first else { return nil }
        var keys: [String] = []
        var planar = true, cylindrical = false
        for pick in picks {
            guard pick.kind == .face, part.active[pick.version.bodyId] == pick.version,
                  let mesh = part.versions[pick.version]?.scene.mesh else { return nil }
            let key = mesh.preferredFaceReference(pick.key)
            guard let ordinal = mesh.faceOrdinal(for: key) else { return nil }
            keys.append(key)
            planar = planar && mesh.hasPersistentPlanarFace(for: key)
            cylindrical = mesh.cylindricalFaceKeys.contains(ordinal)
        }
        let replace = keys.count == 2 && planar
        guard replace || picks.allSatisfy({ $0.version == first.version }) else { return nil }
        let single = keys.count == 1
        let op: LocalFaceParameters.Operation = replace ? .replace : single && planar ? .move : single && cylindrical ? .diameter : .remove
        return LocalFaceEdit(id: CADID(), version: first.version, key: keys[0], operation: op, editing: false,
                             distance: replace ? 0 : op == .move ? 2 : nil, additional: Array(keys.dropFirst()),
                             reference: replace ? picks[1].version : nil)
    }
}

extension MacCadMCP {
    static let localFaceTool = tool("edit_face", """
        Edit authored get_topology face selectors on STEP or native solids. Move a plane by signed distance, replace it up to another plane with optional distance, heal a through-hole or remove faces by extending neighbors. With remove, connectedBore true follows a single bore wall to its coaxial steps and flat bottom. Size one complete cylindrical wall with operation diameter and either diameter or radius in mm. Tilt a plane with angleDegrees (±60). Positive angles lower the face along headingDegrees from projected +X (+Y near X normals), right-handed around its outward normal. pivotOffset shifts the hinge from the area centroid along that heading in mm. Supply featureID and changed dimensions to revise an edit. Preview without committing.
        """,
        ["revision": integer, "support": faceSelector, "operation": choice(["move", "heal", "remove", "replace", "diameter", "tilt"]),
         "distance": number, "diameter": number, "radius": number, "angleDegrees": number, "headingDegrees": number, "pivotOffset": number,
         "connectedBore": boolean,
         "additionalFaces": ["type": "array", "items": faceSelector, "minItems": 1, "maxItems": 31] as Object,
         "replacement": faceSelector, "featureID": string, "preview": boolean], requiring: ["revision"])

    func editFace(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let revision = doc.part.package.manifest.revision
        let preview = try args.optional("preview") ?? false
        let distance: Double? = try args.optional("distance")
        var item: LocalFaceEdit
        if let id: CADID = try args.optional("featureID") {
            guard args.values["support"] == nil, args.values["operation"] == nil,
                  args.values["replacement"] == nil, args.values["additionalFaces"] == nil,
                  let found = LocalFaceEdit.existing(id, in: doc.part), found.editable else {
                throw MCPFailure("Choose an enabled face edit and supply only the new dimensions.")
            }
            item = found
        } else {
            let operation: LocalFaceParameters.Operation = try args.required("operation")
            guard operation != .wrap, (operation == .replace) == (args.values["replacement"] != nil),
                  operation == .remove || args.values["additionalFaces"] == nil else {
                throw MCPFailure("Only replace requires a replacement face. Only remove accepts additionalFaces.")
            }
            let support = Arguments(values: try args.object("support"))
            let face = try supportFace(support, in: doc.part, shellMethod: operation == .remove ? .thickenInward : [.diameter, .heal].contains(operation) ? .offset : nil)
            var edit = LocalFaceEdit(id: CADID(), version: face.body.version, key: face.key, operation: operation, editing: false, distance: distance)
            if operation == .replace {
                let other = try planarFace(Arguments(values: args.object("replacement")), in: doc.part)
                edit.reference = other.body.version
                edit.additional = [other.key]
            } else if args.values["additionalFaces"] != nil {
                let faces = try args.array("additionalFaces")
                guard (1...31).contains(faces.count) else { throw MCPFailure("Choose 1–31 additional faces.") }
                edit.additional = try faces.map { raw in
                    guard let value = raw as? Object else { throw MCPFailure("Expected a face selector.") }
                    let other = try supportFace(Arguments(values: value), in: doc.part, shellMethod: .thickenInward)
                    guard other.body.version == face.body.version else { throw MCPFailure("Delete faces on a single solid.") }
                    return other.key
                }
            }
            item = edit
        }
        let diameter: Double? = try args.optional("diameter"), radius: Double? = try args.optional("radius")
        let angle: Double? = try args.optional("angleDegrees"), heading: Double? = try args.optional("headingDegrees")
        let offset: Double? = try args.optional("pivotOffset")
        guard (diameter == nil || radius == nil), item.operation == .diameter || (diameter == nil && radius == nil),
              item.operation == .tilt || (angle == nil && heading == nil && offset == nil) else {
            throw MCPFailure("Supply either diameter or radius for a cylinder. Only Tilt Face takes angle, heading and pivot offset.")
        }
        item.distance = distance
        if item.operation == .diameter {
            item.diameter = diameter ?? radius.map { $0 * 2 }
        } else if item.operation == .tilt {
            guard let radians = angle.map({ $0 * .pi / 180 }) ?? item.tilt?.angle,
                  angle != nil || heading != nil || offset != nil else { throw MCPFailure("Supply a tilt angle in degrees.") }
            item.tilt = .init(angle: radians, heading: heading.map { $0 * .pi / 180 } ?? item.tilt?.heading ?? 0,
                              pivotOffset: offset ?? item.tilt?.pivotOffset ?? 0)
        } else if item.editing && distance == nil { throw MCPFailure("Supply the new face offset.") }
        if try args.optional("connectedBore") ?? false { item = try await item.includingConnectedBore(in: doc) }
        let result = try await item.run(in: doc, revision: revision, preview: preview)
        var receipt: Object = ["revision": doc.part.package.manifest.revision, "preview": preview, "operation": item.operation.rawValue,
                "featureID": item.id.description, "bodyID": item.version.bodyId.description,
                "volumeChangeMM3": result.change, "volumeMM3": result.body.scene.properties.volume]
        if item.operation == .remove { receipt["facesRemoved"] = 1 + item.additional.count }
        if let diameter = item.diameter { receipt["diameterMM"] = diameter }
        if let tilt = item.tilt {
            receipt["angleDegrees"] = tilt.angle * 180 / .pi
            receipt["headingDegrees"] = tilt.heading * 180 / .pi
            receipt["pivotOffsetMM"] = tilt.pivotOffset
        }
        return receipt
    }
}

struct LocalFaceEditor: View {
    @ObservedObject var document: SceneDocument
    let item: LocalFaceEdit
    @State private var selected: LocalFaceParameters.Operation?
    @State private var size = ""
    @State private var initialDiameter: Double?
    @State private var radius = false
    @State private var connectedBore = false
    @State private var angle = "5"
    @State private var heading = "0"
    @State private var offset = "0"
    private var operation: LocalFaceParameters.Operation { selected ?? item.operation }
    @State private var distance = ""
    @State private var revision: UInt64 = 0
    @State private var task: Task<Void, Never>?
    @State private var report = ""
    @State private var preview: DisplayMesh?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Edit Faces", systemImage: "cube.transparent").font(.title2.bold())
            if item.options.count > 1 {
                Picker("Operation", selection: Binding(get: { operation }, set: { selected = $0; invalidate() })) {
                    ForEach(item.options, id: \.rawValue) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).disabled(task != nil)
            } else {
                Text(item.operation.title).font(.headline)
            }
            if let source = document.part.versions[item.version]?.scene.mesh {
                ReferencePlot(lines: InspectionLine.outline(source), overlay: preview.map(InspectionLine.outline) ?? [])
                    .frame(height: 232)
            }
            if operation == .diameter {
                HStack {
                    Picker("Size", selection: $radius) {
                        Text("Diameter").tag(false)
                        Text("Radius").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).disabled(task != nil)
                        .onChange(of: radius) { _, new in
                            if let value = number(size) { size = formatted(new ? value / 2 : value * 2) }
                            invalidate()
                        }
                    field("mm", $size)
                }
                if let initialDiameter { Text("Original Ø \(formatted(initialDiameter)) mm · Axis and shoulder positions stay fixed.").foregroundStyle(.secondary) }
            } else if operation == .tilt {
                field("Tilt (°)", $angle)
                field("Heading (°)", $heading)
                field("Pivot offset (mm)", $offset)
                Text("Positive tilt lowers the face along the heading. Measure heading from projected +X (+Y near X normals) around the outward normal. Offset the hinge from the face center along this heading.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if operation == .remove {
                if item.operation == .diameter {
                    Toggle("Include connected bore steps and flat bottom", isOn: $connectedBore)
                        .disabled(task != nil).onChange(of: connectedBore) { _, _ in invalidate() }
                }
                Text("Extend neighboring faces to close the gap. For a pocket, select the walls and floor together.").foregroundStyle(.secondary)
            } else if operation == .move || operation == .replace {
                field("Offset (mm)", $distance)
                Text(item.operation == .move ? "Positive extends the face. Negative trims it. Shift-click a second plane before opening Edit Faces to replace the first."
                     : "Extend or trim the first face to the plane of the second in authored coordinates. Positive offsets follow the second face’s outward normal.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Fill the selected through-hole and merge both planar rims.").foregroundStyle(.secondary)
            }
            Text(report.isEmpty ? "Preview to compare the original outline with the proposed solid." : report)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if task != nil { ProgressView().controlSize(.small) }
                Button("Preview") { run(true) }.disabled(task != nil)
                Button("Apply") { run(false) }.keyboardShortcut(.defaultAction).disabled(task != nil || preview == nil)
            }
        }.padding(22).frame(width: 480)
        .onAppear {
            revision = document.part.package.manifest.revision
            distance = formatted(item.distance ?? 0)
            if let diameter = item.diameter { size = formatted(diameter) }
            if let tilt = item.tilt {
                angle = formatted(tilt.angle * 180 / .pi)
                heading = formatted(tilt.heading * 180 / .pi)
                offset = formatted(tilt.pivotOffset)
            }
        }
        .task {
            guard item.operation == .diameter, let solid = document.part.versions[item.version]?.scene.solid,
                  let value = try? await document.geometry.diameter(of: solid, key: item.key, source: .face) else { return }
            initialDiameter = value
            if size.isEmpty { size = formatted(radius ? value / 2 : value) }
        }
        .onDisappear { task?.cancel() }
    }

    private func formatted(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...8))) }
    private func number(_ text: String) -> Double? { try? Double(text, format: .number) }
    private func invalidate() { preview = nil; report = "" }
    private func field(_ title: String, _ value: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: value).frame(width: 122).disabled(task != nil)
                .onChange(of: value.wrappedValue) { _, _ in invalidate() }
        }
    }

    private func run(_ checking: Bool) {
        var edit = item
        edit.operation = operation
        edit.distance = nil
        switch operation {
        case .remove: edit.reference = nil
        case .diameter:
            guard let value = number(size) else { report = "Enter a size in millimeters."; return }
            edit.diameter = radius ? value * 2 : value
        case .tilt:
            guard let degrees = number(angle), let direction = number(heading), let pivot = number(offset) else {
                report = "Enter the tilt, heading and pivot offset."; return
            }
            edit.tilt = .init(angle: degrees * .pi / 180, heading: direction * .pi / 180, pivotOffset: pivot)
        case .move, .replace:
            guard let value = number(distance) else { report = "Enter an offset in millimeters."; return }
            edit.distance = value
        case .heal, .wrap: break
        }
        task = Task { @MainActor in
            defer { task = nil }
            do {
                if edit.operation == .remove && connectedBore { edit = try await edit.includingConnectedBore(in: document) }
                let result = try await edit.run(in: document, revision: revision, preview: checking)
                if !checking { dismiss(); return }
                preview = result.body.scene.mesh
                let summary = edit.operation == .remove ? "Faces removed: \(edit.additional.count + 1)." : "Gold shows the proposed solid."
                report = "\(summary) Volume change \(result.change.formatted(.number.precision(.fractionLength(0...3)))) mm³."
            } catch { preview = nil; report = error.localizedDescription }
        }
    }
}
