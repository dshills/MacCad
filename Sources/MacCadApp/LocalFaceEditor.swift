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
    var bore: LocalFaceParameters.BoreLayout?
    var ribs: LocalFaceParameters.Ribs?
    var secondSetback, endScale: Double?
    var editable: Bool { [.move, .replace, .diameter, .tilt, .boreLayout, .faceBlend, .curvatureBlend, .ribs].contains(operation) }
    var options: [LocalFaceParameters.Operation] {
        guard !editing else { return [operation] }
        switch operation {
        case .diameter: return [.diameter, .boreLayout, .heal, .remove]
        case .move: return [.move, .tilt, .remove]
        case .replace where reference == version: return [.replace, .faceBlend, .curvatureBlend, .fullRound, .ribs, .remove]
        case .remove where additional.count == 1: return [.remove, .faceBlend]
        default: return [operation]
        }
    }
    var menuTitle: String {
        switch operation {
        case .diameter: "Change Diameter, Lay Out Bores or Heal…"
        case .move: "Move, Tilt or Delete Face…"
        case .replace where reference == version: "Replace Face, Blend, Full Round, Ribs or Heal…"
        case .remove where additional.count == 1: "Delete and Heal or Face Blend…"
        default: options.count > 1 ? operation.title + " or Delete and Heal…" : operation.title + "…"
        }
    }

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        guard let feature = part.package.manifest.features.first(where: { $0.id == id && $0.enabled }),
              case .localFace(let p) = feature.parameters, p.operation != .wrap, let input = try? feature.validatedLocalFaceInputs() else { return nil }
        return Self(id: id, version: input.target, key: input.key, operation: p.operation, editing: true, distance: p.distance,
                    additional: input.additional, reference: input.reference, diameter: p.diameter, tilt: p.tilt, bore: p.bore, ribs: p.ribs,
                    secondSetback: p.secondSetback, endScale: p.endScale)
    }

    /// Freeze the exact repair set in history so later topology changes cannot
    /// silently remove a new shoulder that was never part of this preview.
    @MainActor func includingConnectedBore(in document: SceneDocument) async throws -> Self {
        guard operation == .remove || operation == .boreLayout, !editing, additional.isEmpty,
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
        let params = Feature.Parameters.localFace(try .init(operation: operation, distance: distance, diameter: diameter, tilt: tilt, bore: bore, ribs: ribs,
                                                          secondSetback: secondSetback, endScale: endScale))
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
        var planar = true, cylindrical = true
        for pick in picks {
            guard pick.kind == .face, part.active[pick.version.bodyId] == pick.version,
                  let mesh = part.versions[pick.version]?.scene.mesh else { return nil }
            let key = mesh.preferredFaceReference(pick.key)
            guard let ordinal = mesh.faceOrdinal(for: key) else { return nil }
            keys.append(key)
            planar = planar && mesh.hasPersistentPlanarFace(for: key)
            cylindrical = cylindrical && mesh.cylindricalFaceKeys.contains(ordinal)
        }
        let replace = keys.count == 2 && (planar || (cylindrical && first.version != picks[1].version))
        guard replace || picks.allSatisfy({ $0.version == first.version }) else { return nil }
        let single = keys.count == 1
        let op: LocalFaceParameters.Operation = replace ? .replace : single && planar ? .move : single && cylindrical ? .diameter : .remove
        return LocalFaceEdit(id: CADID(), version: first.version, key: keys[0], operation: op, editing: false,
                             distance: replace ? 0 : op == .move ? 2 : nil, additional: Array(keys.dropFirst()),
                             reference: replace ? picks[1].version : nil)
    }
}

extension MacCadMCP {
    private static let boreXYZ: Object = ["type": "array", "items": number, "minItems": 3, "maxItems": 3]
    static let localFaceTool = tool("edit_face", """
        For alignDepth supply a native depth-driving support plane alone to list alignmentFace selectors from other visible solids in assembled position. Supply one returned alignmentFace to preview or apply the matching depth once. Preserves the driver, adds no constraint, and rejects linked formulas.
        For ribs select an inside corner between perpendicular planes. Use support for the base and tangentFace for the wall. Supply ribs with reach along the base, rise along the wall, thickness in mm and count 1–64. The common edge sets the pitch. Revise with featureID and a replacement ribs object.
        For curvatureBlend use two planes sharing one straight edge. Supply setback in mm on support, optional secondSetback on tangentFace (defaults to setback) and endScale (defaults to 1) scaling both at the far end. Direction follows first normal cross second. Edits with featureID and setback preserve optional values unless replaced. Set secondSetback to 0 to link it to setback again.
        For faceBlend select adjacent support and tangentFace on the same solid. Enter a positive radius in mm. To revise the radius, pass featureID and radius alone.
        For fullRound select the rectangular end as support and an adjacent perpendicular plane of the same body as tangentFace. Radius equals half the distance to its opposite wall. Omit distance and radius.
        Edit authored get_topology face selectors on STEP or native solids. Move a plane by signed distance, match a complete cylinder to a coaxial cylinder using replace with distance along the guide normal (positive grows an outer guide or shrinks a bore), replace a plane up to another plane with optional distance (a crossing plane can tilt the target up to 60°), heal a through-hole or remove faces by extending neighbors. With remove, connectedBore true follows a single bore wall to its coaxial steps, countersink and flat or pointed bottom. With boreLayout, pick one cylinder to move or pattern its entire connected bore. Set offsetMM in authored XYZ perpendicular to the axis. For 2–32 copies including the first, use pitchMM for a row or sweepDegrees and pivotMM for a circular array (right hand about the bore axis with dominant coordinate positive, ties X then Y). Full circles omit the duplicate endpoint. A partial sweep includes both ends. Size one complete cylindrical wall with operation diameter and either diameter or radius in mm. Tilt a plane with angleDegrees (±60). Positive angles lower the face along headingDegrees from projected +X (+Y near X normals), right-handed around its outward normal. pivotOffset shifts the hinge from the area centroid along that heading in mm. Supply featureID and changed dimensions to revise an edit. Preview without committing.
        """,
        ["revision": integer, "support": faceSelector, "alignmentFace": faceSelector, "operation": choice(["alignDepth", "move", "heal", "remove", "replace", "diameter", "tilt", "boreLayout", "fullRound", "faceBlend", "curvatureBlend", "ribs"]),
         "setback": number, "secondSetback": number, "endScale": number,
         "ribs": modelingObject(["reach": number, "rise": number, "thickness": number, "count": integer], requiring: ["reach", "rise", "thickness", "count"]),
         "distance": number, "diameter": number, "radius": number, "angleDegrees": number, "headingDegrees": number, "pivotOffset": number,
         "connectedBore": boolean, "offsetMM": boreXYZ, "copies": integer,
         "pitchMM": boreXYZ, "pivotMM": boreXYZ, "sweepDegrees": number,
         "additionalFaces": ["type": "array", "items": faceSelector, "minItems": 1, "maxItems": 31] as Object,
         "replacement": faceSelector, "tangentFace": faceSelector, "featureID": string, "preview": boolean], requiring: ["revision"])

    private func boreReceipt(_ layout: LocalFaceParameters.BoreLayout, faces: Int) -> Object {
        var result: Object = ["copies": layout.copies, "offsetMM": vector(layout.offset), "facesPerBore": faces]
        if layout.sweep != 0 {
            result["pivotMM"] = vector(layout.pivot)
            result["sweepDegrees"] = layout.sweep * 180 / .pi
        } else if layout.copies > 1 { result["pitchMM"] = vector(layout.pitch) }
        return result
    }

    func editFace(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        if args.values["operation"] as? String == "alignDepth" { return try await alignDepth(args, in: doc) }
        guard !args.has("alignmentFace") else { throw MCPFailure("Use alignmentFace only with alignDepth.") }
        let revision = doc.part.package.manifest.revision
        let preview = try args.optional("preview") ?? false
        let distance: Double? = try args.optional("distance")
        var item: LocalFaceEdit
        if let id: CADID = try args.optional("featureID") {
            guard args.values["support"] == nil, args.values["operation"] == nil,
                  args.values["replacement"] == nil, args.values["additionalFaces"] == nil, args.values["tangentFace"] == nil,
                  let found = LocalFaceEdit.existing(id, in: doc.part), found.editable else {
                throw MCPFailure("Choose an enabled face edit and supply only the new dimensions.")
            }
            item = found
        } else {
            let operation: LocalFaceParameters.Operation = try args.required("operation")
            guard operation != .wrap, (operation == .replace) == (args.values["replacement"] != nil),
                  (operation == .fullRound || operation == .faceBlend || operation == .curvatureBlend || operation == .ribs) == (args.values["tangentFace"] != nil),
                  operation == .remove || args.values["additionalFaces"] == nil else {
                throw MCPFailure("Supply tangentFace for fullRound, faceBlend, curvatureBlend or ribs, replacement for replace and additionalFaces only for remove.")
            }
            let support = Arguments(values: try args.object("support"))
            let face = try supportFace(support, in: doc.part, shellMethod: (operation == .remove || operation == .faceBlend) ? .thickenInward : [.diameter, .heal, .boreLayout, .replace].contains(operation) ? .offset : nil)
            var edit = LocalFaceEdit(id: CADID(), version: face.body.version, key: face.key, operation: operation, editing: false, distance: distance)
            if operation == .replace || operation == .fullRound || operation == .faceBlend || operation == .curvatureBlend || operation == .ribs {
                let selector = try args.sub(operation == .replace ? "replacement" : "tangentFace")
                let other = try supportFace(selector, in: doc.part, shellMethod: operation == .faceBlend ? .thickenInward : operation == .replace ? .offset : nil)
                guard operation == .replace || other.body.version == face.body.version else {
                    throw MCPFailure("Choose the end and tangent side on the same body.")
                }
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
        guard (diameter == nil || radius == nil), item.operation == .diameter || (diameter == nil && (radius == nil || item.operation == .faceBlend)),
              item.operation == .tilt || (angle == nil && heading == nil && offset == nil) else {
            throw MCPFailure("Supply either diameter or radius for a cylinder. Only Tilt Face takes angle, heading and pivot offset.")
        }
        let layoutFields = ["offsetMM", "copies", "pitchMM", "pivotMM", "sweepDegrees"]
        let hasLayout = layoutFields.contains { args.values[$0] != nil }
        guard item.operation == .boreLayout || !hasLayout else {
            throw MCPFailure("Only Bore Layout accepts offsetMM, copies, pitchMM, pivotMM and sweepDegrees.")
        }
        guard (item.operation == .ribs) == args.has("ribs") else {
            throw MCPFailure("Supply the ribs object only for a Corner Ribs feature.")
        }
        guard (item.operation == .curvatureBlend) == args.has("setback"),
              item.operation == .curvatureBlend || !args.hasAny(["secondSetback", "endScale"]) else {
            throw MCPFailure("Supply setback only for a Curvature Blend.")
        }
        item.distance = distance
        if item.operation == .curvatureBlend {
            guard distance == nil else { throw MCPFailure("Use setback for Curvature Blend.") }
            item.distance = try args.required("setback")
            if let second: Double = try args.optional("secondSetback") { item.secondSetback = second == 0 ? nil : second }
            if let scale: Double = try args.optional("endScale") { item.endScale = scale == 1 ? nil : scale }
        } else if item.operation == .ribs {
            item.ribs = try args.required("ribs")
        } else if item.operation == .boreLayout {
            guard args.values["connectedBore"] == nil, distance == nil else {
                throw MCPFailure("Bore Layout follows connected steps automatically. Use offsetMM to move them.")
            }
            if item.editing && !hasLayout, let bore = item.bore {
                return ["revision": revision, "featureID": item.id.description, "bodyID": item.version.bodyId.description,
                        "operation": item.operation.rawValue, "layout": boreReceipt(bore, faces: item.additional.count + 1)]
            }
            var layout = item.bore ?? .init()
            if let point: SIMD3<Double> = try args.optional("offsetMM") { layout.offset = point }
            if let count: Int = try args.optional("copies") {
                layout.copies = count
                if count == 1 { layout.pitch = .zero; layout.pivot = .zero; layout.sweep = 0 }
            }
            if let pitch: SIMD3<Double> = try args.optional("pitchMM") {
                layout.pitch = pitch; layout.pivot = .zero; layout.sweep = 0
            }
            if let point: SIMD3<Double> = try args.optional("pivotMM") { layout.pivot = point }
            if let sweep: Double = try args.optional("sweepDegrees") {
                guard args.values["pitchMM"] == nil, sweep != 0 else { throw MCPFailure("Use a nonzero sweep instead of linear pitch.") }
                layout.sweep = sweep * .pi / 180; layout.pitch = .zero
            }
            item.bore = layout
            if !item.editing { item = try await item.includingConnectedBore(in: doc) }
        } else if item.operation == .faceBlend {
            guard let radius, distance == nil else { throw MCPFailure("Supply radius in mm for a Face Blend.") }
            item.distance = radius
        } else if item.operation == .diameter {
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
        if let ribs = item.ribs { receipt["ribs"] = try json(ribs) }
        if item.operation == .curvatureBlend {
            receipt["setbackMM"] = item.distance
            receipt["secondSetbackMM"] = item.secondSetback ?? item.distance
            receipt["endScale"] = item.endScale ?? 1
        }
        if item.operation == .faceBlend { receipt["radiusMM"] = item.distance }
        if let diameter = item.diameter { receipt["diameterMM"] = diameter }
        if let bore = item.bore {
            receipt["layout"] = boreReceipt(bore, faces: item.additional.count + 1)
        }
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
    @State private var secondSize = ""
    @State private var scalePercent = "100"
    @State private var initialDiameter: Double?
    @State private var radius = false
    @State private var connectedBore = false
    @State private var reach = "8"
    @State private var rise = "12"
    @State private var web = "2"
    @State private var ribCount = 1
    private enum LayoutMode: String, CaseIterable { case move = "Move", row = "Linear", ring = "Circular" }
    @State private var layoutMode = LayoutMode.move
    @State private var displacement = ["0", "0", "0"]
    @State private var pitch = ["15", "0", "0"]
    @State private var pivot = ["0", "0", "0"]
    @State private var copies = 4
    @State private var sweep = "360"
    @State private var angle = "5"
    @State private var heading = "0"
    @State private var offset = "0"
    private var operation: LocalFaceParameters.Operation { selected ?? item.operation }
    @State private var distance = ""
    @State private var revision: UInt64 = 0
    @State private var task: Task<Void, Never>?
    @State private var applying = false
    @State private var live = true
    @State private var pending: UUID?
    @State private var report = ""
    @State private var preview: DisplayMesh?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Edit Faces", systemImage: "cube.transparent").font(.title2.bold())
                Spacer()
                Toggle("Live preview", isOn: $live).toggleStyle(.switch).controlSize(.small)
                    .disabled(applying).onChange(of: live) { _, on in
                        if !on { pending = nil }
                        else if preview == nil { invalidate() }
                    }
            }
            if item.options.count > 1 {
                Picker("Operation", selection: Binding(get: { operation }, set: { selected = $0; invalidate() })) {
                    ForEach(item.options, id: \.rawValue) { Text($0 == .diameter ? "Diameter" : $0.title).tag($0) }
                }.pickerStyle(.menu).disabled(applying)
            } else {
                Text(item.operation.title).font(.headline)
            }
            if let source = document.part.versions[item.version]?.scene.mesh {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        Label("Original", systemImage: "minus").foregroundStyle(.cyan)
                        if preview != nil { Label("Proposed", systemImage: "minus").foregroundStyle(.yellow) }
                    }.font(.caption.weight(.medium)).padding(.horizontal, 12).frame(height: 26)
                    ReferencePlot(lines: InspectionLine.outline(source), overlay: preview.map(InspectionLine.outline) ?? [])
                        .frame(height: 206)
                }.background(Color(red: 0.10, green: 0.16, blue: 0.24), in: RoundedRectangle(cornerRadius: 12))
            }
            if operation == .diameter {
                HStack {
                    Picker("Size", selection: $radius) {
                        Text("Diameter").tag(false)
                        Text("Radius").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).disabled(applying)
                        .onChange(of: radius) { _, new in
                            if let value = number(size) { size = formatted(new ? value / 2 : value * 2) }
                            invalidate()
                        }
                    field("mm", $size)
                }
                if let initialDiameter { Text("Original Ø \(formatted(initialDiameter)) mm · Axis and shoulder positions stay fixed.").foregroundStyle(.secondary) }
            } else if operation == .boreLayout {
                layoutControls
            } else if operation == .tilt {
                field("Tilt (°)", $angle)
                field("Heading (°)", $heading)
                field("Pivot offset (mm)", $offset)
                Text("Positive tilt lowers the face along the heading. Measure heading from projected +X (+Y near X normals) around the outward normal. Offset the hinge from the face center along this heading.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if operation == .ribs {
                field("Reach along base (mm)", $reach)
                field("Rise along wall (mm)", $rise)
                field("Thickness (mm)", $web)
                Stepper("Ribs · \(ribCount)", value: $ribCount, in: 1...64)
                    .disabled(applying).onChange(of: ribCount) { _, _ in invalidate() }
                Text("Pick the base first, then the wall. Ribs remain centered in equal divisions of the straight inside corner.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if operation == .curvatureBlend {
                field("First setback (mm)", $size)
                field("Second setback (mm)", $secondSize)
                field("End scale (%)", $scalePercent)
                Text("Leave the second setback blank to follow the first. Both taper toward the end along the cross product of the two outward normals. The blend meets both planes with zero curvature.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if operation == .faceBlend {
                field("Radius (mm)", $size)
                Text("Round every sharp edge shared by these faces. The blend follows their boundary when the model changes.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if operation == .fullRound {
                Text("Replace the first rectangular end with a half cylinder tangent to the second face and its opposite wall. The radius follows half the wall spacing.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if operation == .remove {
                if item.operation == .diameter {
                    Toggle("Include bore steps, countersink and bottom", isOn: $connectedBore)
                        .disabled(applying).onChange(of: connectedBore) { _, _ in invalidate() }
                }
                Text("Extend neighboring faces to close the gap. For a pocket, select the walls and floor together.").foregroundStyle(.secondary)
            } else if operation == .move || operation == .replace {
                field("Offset (mm)", $distance)
                if let mesh = document.part.versions[item.version]?.scene.mesh, let ordinal = mesh.faceOrdinal(for: item.key),
                   mesh.cylindricalFaceKeys.contains(ordinal) {
                    Text("Match the second cylinder on a shared axis. A positive radial offset adds to an outside radius or subtracts from a bore radius.")
                        .foregroundStyle(.secondary)
                } else {
                    Text(item.operation == .move ? "A positive offset extends the face. A negative offset trims it."
                         : "Match the second plane in authored coordinates. A crossing plane can tilt the face up to 60°. Positive offsets follow the second face’s outward normal.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Fill the selected through-hole and merge both planar rims.").foregroundStyle(.secondary)
            }
            if !report.isEmpty {
                Label(report, systemImage: preview == nil ? "info.circle" : "checkmark.circle")
                    .font(.callout).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            EditorStatusFooter(busy: task != nil,
                               status: pending != nil || (task != nil && !applying) ? "Checking geometry…" : "",
                               confirmDisabled: preview == nil,
                               onCancel: { task?.cancel(); dismiss() }, onPreview: { run(true) }, onConfirm: { run(false) })
        }.padding(22).frame(width: 480)
        .onAppear {
            revision = document.part.package.manifest.revision
            distance = formatted(item.distance ?? 0)
            if let diameter = item.diameter { size = formatted(diameter) }
            else if item.options.contains(.faceBlend) || item.operation == .curvatureBlend { size = formatted(item.editing ? item.distance ?? 2 : 2) }
            if let second = item.secondSetback { secondSize = formatted(second) }
            if let scale = item.endScale { scalePercent = formatted(scale * 100) }
            if let ribs = item.ribs {
                reach = formatted(ribs.reach); rise = formatted(ribs.rise)
                web = formatted(ribs.thickness); ribCount = ribs.count
            }
            if let bore = item.bore {
                displacement = strings(bore.offset)
                if bore.copies > 1 {
                    copies = bore.copies
                    if bore.sweep != 0 {
                        layoutMode = .ring; sweep = formatted(bore.sweep * 180 / .pi); pivot = strings(bore.pivot)
                    } else { layoutMode = .row; pitch = strings(bore.pitch) }
                }
            }
            if let tilt = item.tilt {
                angle = formatted(tilt.angle * 180 / .pi); heading = formatted(tilt.heading * 180 / .pi); offset = formatted(tilt.pivotOffset)
            }
        }
        .task {
            guard item.operation == .diameter, let solid = document.part.versions[item.version]?.scene.solid,
                  let value = try? await document.geometry.diameter(of: solid, key: item.key, source: .face) else { return }
            initialDiameter = value
            if size.isEmpty { size = formatted(radius ? value / 2 : value) }
        }
        .task(id: pending) {
            guard let request = pending else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, pending == request, live, !applying else { return }
            run(true)
        }
        .onDisappear { task?.cancel() }
    }

    private var layoutControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            CasePicker("Pattern", selection: $layoutMode, label: \.rawValue)
                .pickerStyle(.segmented).onChange(of: layoutMode) { _, _ in invalidate() }
            if layoutMode != .move {
                Stepper("Positions including first · \(copies)", value: $copies, in: 2...32)
                    .onChange(of: copies) { _, _ in invalidate() }
            }
            xyz("Offset", $displacement)
            if layoutMode == .row { xyz("Pitch", $pitch) }
            if layoutMode == .ring {
                xyz("Pivot", $pivot)
                field("Sweep (°)", $sweep)
            }
            Text(layoutMode == .ring
                 ? "Offset the first bore, then rotate around the axis through the pivot. A full circle spaces all positions evenly. Partial arcs include both ends."
                 : "Move all steps, countersink and flat or pointed bottom together. Enter authored XYZ distances in mm perpendicular to the bore. Keep all positions on the original surface.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.disabled(applying)
    }

    private func xyz(_ label: String, _ values: Binding<[String]>) -> some View {
        HStack {
            Text(label + " (mm)").frame(width: 96, alignment: .leading)
            ForEach(0..<3, id: \.self) { index in
                let axis = ["X", "Y", "Z"][index]
                Text(axis).foregroundStyle(.secondary)
                TextField(axis, text: values[index]).labelsHidden().accessibilityLabel(label + " " + axis)
            }
        }.onChange(of: values.wrappedValue) { _, _ in invalidate() }
    }

    private func strings(_ value: SIMD3<Double>) -> [String] {
        [value.x, value.y, value.z].map(formatted)
    }

    private func xyzValue(_ values: [String]) -> SIMD3<Double>? {
        let coordinates = values.compactMap(number)
        return coordinates.count == 3 ? SIMD3<Double>(coordinates) : nil
    }

    private func formatted(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...8))) }
    private func number(_ text: String) -> Double? { try? Double(text, format: .number) }
    private func invalidate() {
        guard !applying else { return }
        task?.cancel()
        task = nil
        preview = nil
        report = ""
        pending = live ? UUID() : nil
    }
    private func field(_ title: String, _ value: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: value).frame(width: 122).disabled(applying)
                .onChange(of: value.wrappedValue) { _, _ in invalidate() }
        }
    }

    private func run(_ checking: Bool) {
        guard task == nil, checking || preview != nil else { return }
        pending = nil
        var edit = item
        edit.operation = operation
        edit.distance = nil
        switch operation {
        case .remove: edit.reference = nil
        case .diameter:
            guard let value = number(size) else { report = "Enter a size in millimeters."; return }
            edit.diameter = radius ? value * 2 : value
            if !item.editing, let initialDiameter, size == formatted(radius ? initialDiameter / 2 : initialDiameter) {
                report = "Enter a different size to compare."
                return
            }
        case .tilt:
            guard let degrees = number(angle), let direction = number(heading), let pivot = number(offset) else {
                report = "Enter the tilt, heading and pivot offset."; return
            }
            edit.tilt = .init(angle: degrees * .pi / 180, heading: direction * .pi / 180, pivotOffset: pivot)
        case .ribs:
            guard let reach = number(reach), let rise = number(rise), let thickness = number(web) else {
                report = "Enter a reach, rise and thickness in millimeters."; return
            }
            edit.ribs = .init(reach: reach, rise: rise, thickness: thickness, count: ribCount)
            edit.reference = item.version
        case .faceBlend, .curvatureBlend:
            guard let value = number(size), value > 0 else { report = "Enter a positive blend size."; return }
            if operation == .curvatureBlend {
                guard let scale = number(scalePercent), scale > 0, secondSize.isEmpty || number(secondSize) != nil else {
                    report = "Enter a positive end scale and an optional second setback."; return
                }
                edit.secondSetback = number(secondSize)
                edit.endScale = scale == 100 ? nil : scale / 100
            }
            edit.distance = value; edit.reference = item.version
        case .move, .replace:
            guard let value = number(distance) else { report = "Enter an offset in millimeters."; return }
            edit.distance = value
        case .boreLayout:
            guard let offset = xyzValue(displacement),
                  let step = layoutMode == .row ? xyzValue(pitch) : .zero,
                  let center = layoutMode == .ring ? xyzValue(pivot) : .zero,
                  let arc = layoutMode == .ring ? number(sweep) : 0 else {
                report = "Enter numeric distances and angles."; return
            }
            edit.bore = .init(offset: offset, copies: layoutMode == .move ? 1 : copies,
                              pitch: step, pivot: center, sweep: arc * .pi / 180)
        case .heal, .wrap, .fullRound: break
        }
        applying = !checking
        task = Task { @MainActor in
            defer { if !Task.isCancelled { task = nil; applying = false } }
            do {
                if !item.editing && (edit.operation == .boreLayout || (edit.operation == .remove && connectedBore)) {
                    edit = try await edit.includingConnectedBore(in: document)
                }
                let result = try await edit.run(in: document, revision: revision, preview: checking)
                try Task.checkCancellation()
                if !checking { dismiss(); return }
                preview = result.body.scene.mesh
                let summary = edit.operation == .remove ? "Faces removed: \(edit.additional.count + 1) · " : ""
                report = "\(summary)Volume change \(result.change.formatted(.number.precision(.fractionLength(0...3)).sign(strategy: .always()))) mm³"
            } catch {
                guard !Task.isCancelled else { return }
                preview = nil
                report = error.localizedDescription
            }
        }
    }
}

extension MacCadMCP {
    private func alignDepth(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let allowed = ["document", "revision", "operation", "support", "alignmentFace", "preview"]
        guard args.values.keys.allSatisfy(allowed.contains), doc.supportsInlineOverlay else {
            throw MCPFailure("Use alignDepth in the main assembly with support, optional alignmentFace and preview.")
        }
        let base = doc.part, revision = base.package.manifest.revision
        let support = try planarFace(args.sub("support"), in: base)
        let mesh = support.body.scene.mesh
        let visible = doc.visibleGeometry
        guard let ordinal = mesh.faceOrdinal(for: support.key),
              let shown = visible.first(where: { $0.version == support.body.version }),
              let key = shown.scene.mesh.faceReferences[ordinal] else {
            throw MCPFailure("Show the support body and choose an active planar face.")
        }
        let pick = SceneDocument.Pick(kind: .face, version: shown.version, key: key, meshOrdinal: ordinal)
        guard let edit = try await DirectFaceEdit.resolve(pick, scope: doc.inlineDimensionScope, in: base, using: doc.geometry),
              let ruler = FaceDepthRuler(edit: edit, part: base, visible: visible, names: doc.bodyDisplayNames) else {
            throw MCPFailure("Choose an extrusion cap, pocket floor or hole depth with a literal driving dimension.")
        }
        try requireRevision(args, in: doc)
        func target(_ stop: FaceDepthRuler.Stop) -> Object {
            let face: Object = ["body": stop.version.bodyId.description, "featureID": stop.version.featureId.description,
                                "reference": stop.reference]
            return ["alignmentFace": face, "bodyName": stop.name, "depthMM": stop.depth,
                    "travelMM": (stop.depth - edit.dimension.value) / edit.scale]
        }
        var receipt: Object = ["revision": revision, "driverID": edit.dimension.featureID.description,
                               "originalDepthMM": edit.dimension.value, "operation": "alignDepth"]
        guard args.has("alignmentFace") else {
            receipt["targets"] = ruler.stops.map(target)
            return receipt
        }
        let guide = try planarFace(args.sub("alignmentFace"), in: base)
        guard let stop = ruler.stops.first(where: { $0.version == guide.body.version && $0.reference == guide.key }) else {
            throw MCPFailure("Choose an alignmentFace returned by alignDepth on this revision.")
        }
        var draft = try InlineSolidDimensionDraft(dimension: edit.dimension, manifest: base.package.manifest)
        draft.ruler = ruler
        draft.align(to: stop)
        let package = try draft.package(from: base.package)
        let preview = try args.optional("preview") ?? false
        let result = try await doc.evaluateMCPModel(at: revision, selection: edit.dimension.featureID, preview: preview) { history in
            let candidate = try await history.prepare(package, editing: edit.dimension.featureID)
            try draft.validate(candidate, against: base)
            return candidate
        }
        receipt["revision"] = preview ? revision : result.package.manifest.revision
        receipt["preview"] = preview
        receipt["target"] = target(stop)
        return receipt
    }
}
