import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct LocalFaceEdit: Identifiable {
    let id: CADID
    let version: BodyVersion
    let key: String
    let operation: LocalFaceParameters.Operation
    let editing: Bool
    var distance: Double?

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        guard let feature = part.package.manifest.features.first(where: { $0.id == id && $0.enabled }),
              case .localFace(let p) = feature.parameters, let input = try? feature.validatedLocalFaceInputs() else { return nil }
        return Self(id: id, version: input.target, key: input.key, operation: p.operation, editing: true, distance: p.distance)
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
                  previous.operation == operation else { throw MCPFailure("The selected local edit changed. Refresh it.") }
            package.manifest.features[index].parameters = params
        } else {
            guard part.active[version.bodyId] == version else { throw MCPFailure("Select a current face.") }
            let owner = package.manifest.features.first { $0.id == version.featureId }?.componentID
            package.manifest.features.append(Feature(params, inputs: [.target(version), .face(version, key)], id: id, componentID: owner))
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
        guard picks.count == 1, let pick = picks.first, pick.kind == .face,
              part.active[pick.version.bodyId] == pick.version, let mesh = part.versions[pick.version]?.scene.mesh else { return nil }
        let key = mesh.preferredFaceReference(pick.key)
        guard let ordinal = mesh.faceOrdinal(for: key) else { return nil }
        let move = mesh.hasPersistentPlanarFace(for: key)
        guard move || mesh.cylindricalFaceKeys.contains(ordinal) else { return nil }
        return LocalFaceEdit(id: CADID(), version: pick.version, key: key, operation: move ? .move : .heal,
                             editing: false, distance: move ? 2 : nil)
    }
}

extension MacCadMCP {
    static let localFaceTool = tool("edit_face", "Move a planar end along its outward normal by a signed distance in mm, or heal an uninterrupted cylindrical through-hole. Supply operation and support from get_topology in authored space. To revise a move supply featureID and distance instead. Preview evaluates without committing.",
        ["revision": integer, "support": faceSelector, "operation": choice(["move", "heal"]), "distance": number,
         "featureID": string, "preview": boolean], requiring: ["revision"])

    func editFace(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let revision = doc.part.package.manifest.revision
        let preview = try args.optional("preview") ?? false
        let distance: Double? = try args.optional("distance")
        let item: LocalFaceEdit
        if let id: CADID = try args.optional("featureID") {
            guard args.values["support"] == nil, args.values["operation"] == nil,
                  var found = LocalFaceEdit.existing(id, in: doc.part), found.operation == .move else {
                throw MCPFailure("Choose an enabled Move Face ID and supply only the new distance.")
            }
            found.distance = distance
            item = found
        } else {
            let operation: LocalFaceParameters.Operation = try args.required("operation")
            let support = Arguments(values: try args.object("support"))
            let face = try supportFace(support, in: doc.part, shellMethod: operation == .move ? nil : .offset)
            item = LocalFaceEdit(id: CADID(), version: face.body.version, key: face.key, operation: operation, editing: false, distance: distance)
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
    @State private var distance = ""
    @State private var revision: UInt64 = 0
    @State private var task: Task<Void, Never>?
    @State private var report = ""
    @State private var preview: DisplayMesh?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(item.operation == .move ? "Move Face" : "Heal Hole", systemImage: "cube.transparent").font(.title2.bold())
            if let source = document.part.versions[item.version]?.scene.mesh {
                ReferencePlot(lines: InspectionLine.outline(source), overlay: preview.map(InspectionLine.outline) ?? [])
                    .frame(height: 232)
            }
            if item.operation == .move {
                TextField("Offset (mm)", text: $distance).disabled(task != nil).onChange(of: distance) { _, _ in preview = nil; report = "" }
                Text("Positive moves outward. Negative trims the selected end.").foregroundStyle(.secondary)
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
            if let value = item.distance { distance = value.formatted(.number.precision(.fractionLength(0...8))) }
        }
        .onDisappear { task?.cancel() }
    }

    private func run(_ checking: Bool) {
        var edit = item
        if item.operation == .move { edit.distance = try? Double(distance, format: .number) }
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
