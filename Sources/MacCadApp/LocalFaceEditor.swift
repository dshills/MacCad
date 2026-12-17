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
    var acceptsOffset: Bool { operation == .move || operation == .replace }
    var canRemoveInstead: Bool { !editing && operation != .remove && (reference ?? version) == version }

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        guard let feature = part.package.manifest.features.first(where: { $0.id == id && $0.enabled }),
              case .localFace(let p) = feature.parameters, p.operation != .wrap, let input = try? feature.validatedLocalFaceInputs() else { return nil }
        return Self(id: id, version: input.target, key: input.key, operation: p.operation, editing: true, distance: p.distance,
                    additional: input.additional, reference: input.reference)
    }

    @MainActor func run(in document: SceneDocument, revision: UInt64, preview: Bool) async throws -> (body: EvaluatedBody, change: Double) {
        let part = document.part
        guard document.canStartFeature, !document.isExporting, let stock = part.versions[version] else {
            throw MCPFailure("Finish the current operation and select the face again.")
        }
        let params = Feature.Parameters.localFace(try .init(operation: operation, distance: distance))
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
        let op: LocalFaceParameters.Operation = replace ? .replace : single && planar ? .move : single && cylindrical ? .heal : .remove
        return LocalFaceEdit(id: CADID(), version: first.version, key: keys[0], operation: op, editing: false,
                             distance: replace ? 0 : op == .move ? 2 : nil, additional: Array(keys.dropFirst()),
                             reference: replace ? picks[1].version : nil)
    }
}

extension MacCadMCP {
    static let localFaceTool = tool("edit_face", "Edit a native or imported solid using authored get_topology face selectors. Move a planar footprint by signed distance in mm, heal a complete through-hole, remove one or more faces by extending neighbors, or replace a plane up to another face’s plane. For replace, distance is an optional offset along the replacement normal. To revise move or replace supply featureID and distance instead. Preview without committing.",
        ["revision": integer, "support": faceSelector, "operation": choice(["move", "heal", "remove", "replace"]), "distance": number,
         "additionalFaces": ["type": "array", "items": faceSelector, "minItems": 1, "maxItems": 31] as Object,
         "replacement": faceSelector, "featureID": string, "preview": boolean], requiring: ["revision"])

    func editFace(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let revision = doc.part.package.manifest.revision
        let preview = try args.optional("preview") ?? false
        let distance: Double? = try args.optional("distance")
        let item: LocalFaceEdit
        if let id: CADID = try args.optional("featureID") {
            guard args.values["support"] == nil, args.values["operation"] == nil,
                  args.values["replacement"] == nil, args.values["additionalFaces"] == nil, distance != nil,
                  var found = LocalFaceEdit.existing(id, in: doc.part), found.acceptsOffset else {
                throw MCPFailure("Choose an enabled Move Face or Replace Face ID and supply only the new distance.")
            }
            found.distance = distance
            item = found
        } else {
            let operation: LocalFaceParameters.Operation = try args.required("operation")
            guard operation != .wrap, (operation == .replace) == (args.values["replacement"] != nil),
                  operation == .remove || args.values["additionalFaces"] == nil else {
                throw MCPFailure("Only replace requires a replacement face. Only remove accepts additionalFaces.")
            }
            let support = Arguments(values: try args.object("support"))
            let face = try supportFace(support, in: doc.part, shellMethod: operation == .remove ? .thickenInward : operation == .heal ? .offset : nil)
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
        let result = try await item.run(in: doc, revision: revision, preview: preview)
        return ["revision": doc.part.package.manifest.revision, "preview": preview, "operation": item.operation.rawValue,
                "featureID": item.id.description, "bodyID": item.version.bodyId.description,
                "volumeChangeMM3": result.change, "volumeMM3": result.body.scene.properties.volume]
    }
}

struct LocalFaceEditor: View {
    @ObservedObject var document: SceneDocument
    let item: LocalFaceEdit
    @State private var removing = false
    @State private var distance = ""
    @State private var revision: UInt64 = 0
    @State private var task: Task<Void, Never>?
    @State private var report = ""
    @State private var preview: DisplayMesh?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Edit Faces", systemImage: "cube.transparent").font(.title2.bold())
            if item.canRemoveInstead {
                Picker("Operation", selection: $removing) {
                    Text(item.operation.title).tag(false)
                    Text(LocalFaceParameters.Operation.remove.title).tag(true)
                }.pickerStyle(.segmented).disabled(task != nil)
                    .onChange(of: removing) { _, _ in preview = nil; report = "" }
            } else {
                Text(item.operation.title).font(.headline)
            }
            if let source = document.part.versions[item.version]?.scene.mesh {
                ReferencePlot(lines: InspectionLine.outline(source), overlay: preview.map(InspectionLine.outline) ?? [])
                    .frame(height: 232)
            }
            if removing || item.operation == .remove {
                Text("Extend neighboring faces to close the gap. For a pocket, select the walls and floor together.").foregroundStyle(.secondary)
            } else if item.acceptsOffset {
                LabeledContent("Offset (mm)") {
                    TextField("Offset", text: $distance).frame(width: 122).disabled(task != nil)
                        .onChange(of: distance) { _, _ in preview = nil; report = "" }
                }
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
            distance = (item.distance ?? 0).formatted(.number.precision(.fractionLength(0...8)))
        }
        .onDisappear { task?.cancel() }
    }

    private func run(_ checking: Bool) {
        var edit = item
        if removing {
            edit.operation = .remove
            edit.reference = nil
            edit.distance = nil
        } else if item.acceptsOffset {
            guard let value = try? Double(distance, format: .number) else { report = "Enter an offset in millimeters."; return }
            edit.distance = value
        }
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let result = try await edit.run(in: document, revision: revision, preview: checking)
                if !checking { dismiss(); return }
                preview = result.body.scene.mesh
                report = "Gold shows the proposed solid. Volume change \(result.change.formatted(.number.precision(.fractionLength(0...3)))) mm³."
            } catch { preview = nil; report = error.localizedDescription }
        }
    }
}
