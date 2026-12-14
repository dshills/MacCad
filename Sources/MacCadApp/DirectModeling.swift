import MacCadCore
import MacCadSketch
import SwiftUI
import simd

/// A face edit always points at an existing driver. Never infer ownership from the
/// last feature on a body, or from a coincidentally equal diameter elsewhere.
struct DirectFaceEdit: Equatable {
    let pick: SceneDocument.Pick
    let dimension: InlineSolidDimension
    let anchor: SIMD3<Double>
    var axis: SIMD3<Double>?
    var scale: Double = 1

    static func resolve(_ pick: SceneDocument.Pick, scope: InlineSolidDimension.Scope,
                        in part: PartEvaluation, using geometry: GeometryService) async throws -> Self? {
        guard pick.kind == .face, !pick.key.isEmpty, part.active[pick.version.bodyId] == pick.version,
              let displayed = part.assembledBody(pick.version), let local = part.versions[pick.version] else { return nil }
        let mesh = displayed.scene.mesh
        guard let ordinal = mesh.faceOrdinal(for: pick.key, hint: pick.meshOrdinal),
              let triangle = mesh.faceKeys.firstIndex(of: ordinal) else { return nil }
        let vertex = mesh.vertices[Int(mesh.indices[3 * triangle])]
        let point = pick.location ?? mesh.worldPoint(vertex.position)
        let plane = mesh.planarFaceKeys.contains(ordinal)
        let cylinder = mesh.cylindricalFaceKeys.contains(ordinal)
        let features = part.package.manifest.features
        var history: [(Feature, EvaluatedBody)] = []
        for f in features where f.outputs.contains(where: { $0.bodyId == displayed.id }) {
            if let body = part.versions[BodyVersion(displayed.id, f.id)] { history.append((f, body)) }
            if f.id == pick.version.featureId { break }
        }
        // The assembled mesh can carry different persistent keys after a rigid transform.
        let localMesh = local.scene.mesh
        guard let key = localMesh.faceReferences[ordinal], mesh.preferredFaceReference(key) == pick.key else { return nil }
        var ref = key
        func driver(_ f: Feature, _ field: ModelInputError.Field) -> InlineSolidDimension? {
            guard part.states[f.id] == .valid,
                  let (_, title, value) = InlineSolidDimension.fields(of: f.parameters).first(where: { $0.0 == field }),
                  f.parameters.expressionFields.contains(where: { $0.0 == field }) else { return nil }
            return .init(featureID: f.id, featureName: f.name, field: field, title: title, value: value,
                         kind: .length, formula: f.expressions.first { $0.field == field }?.formula, scope: scope)
        }
        for i in history.indices.reversed() {
            try Task.checkCancellation()
            let (f, body) = history[i]
            let source = body.scene.mesh
            guard let index = source.faceOrdinal(for: ref) else { return nil }
            if case .fillet = f.parameters, source.filletFaceKeys.contains(index), let d = driver(f, .amount) {
                return Self(pick: pick, dimension: d, anchor: point)
            }
            if case .extrude(let p) = f.parameters, plane {
                let caps = part.shellOpenings(for: body.version)
                let back = ref == caps.start
                if ref == caps.end || (back && (p.direction == .twoSides || p.direction == .symmetric)) {
                    guard let d = driver(f, back && p.direction == .twoSides ? .reverseDistance : .amount) else { return nil }
                    let (center, normal) = try await geometry.planarFaceCentroid(of: pick.key, on: displayed.scene.solid)
                    return Self(pick: pick, dimension: d, anchor: pick.location ?? center, axis: normal,
                                scale: p.direction == .symmetric ? 2 : 1)
                }
            }
            if i > 0 {
                let prior = history[i - 1].1.scene.mesh
                if prior.faceOrdinal(for: ref) != nil { continue }
                let keys = prior.faceReferences.compactMap { k, v -> String? in
                    if plane { return prior.planarFaceKeys.contains(k) ? v : nil }
                    if cylinder { return prior.cylindricalFaceKeys.contains(k) ? v : nil }
                    return prior.filletFaceKeys.contains(k) ? v : nil
                }
                if let old = try await geometry.predecessor(of: ref, on: body.scene.solid, among: keys) {
                    ref = old
                    continue
                }
            }
            // A join or pocket has no new-body sweep cap. Only consider planes
            // generated here, after excluding faces inherited from the stock.
            if plane, case .extrude(let p) = f.parameters, p.mode != .newBody, p.extent == .distance,
               case .profile(let id)? = f.inputs.first, let sketch = part.sketches[id] {
                let frame = try ExtrudeParameters.startFrame(from: sketch.frame, offset: p.startOffset)
                let (center, normal) = try await geometry.planarFaceCentroid(of: ref, on: body.scene.solid)
                let signed = simd_dot(center - frame.origin, frame.normal)
                let side = p.direction == .reverse || (signed < 0 && (p.direction == .symmetric || p.direction == .twoSides)) ? -1.0 : 1
                let factor = p.mode == .cut ? -1.0 : 1
                let scale = p.direction == .symmetric ? 2.0 : 1
                let field: ModelInputError.Field = side < 0 && p.direction == .twoSides ? .reverseDistance : .amount
                guard let d = driver(f, field), abs(signed * scale - side * d.value) < 1e-6,
                      simd_dot(normal, frame.normal) * side * factor > 0.99999 else { return nil }
                let (world, outward) = try await geometry.planarFaceCentroid(of: pick.key, on: displayed.scene.solid)
                return Self(pick: pick, dimension: d, anchor: pick.location ?? world, axis: outward * factor, scale: scale)
            }
            if plane, case .hole(let hole) = f.parameters {
                let (center, normal) = try await geometry.planarFaceCentroid(of: ref, on: body.scene.solid)
                let depth = simd_dot(hole.frame.origin - center, hole.frame.normal)
                guard simd_dot(normal, hole.frame.normal) > 0.99999 else { return nil }
                for field in [ModelInputError.Field.blindDepth, .entranceDepth] {
                    if let d = driver(f, field), abs(d.value - depth) < 1e-6 {
                        let (world, outward) = try await geometry.planarFaceCentroid(of: pick.key, on: displayed.scene.solid)
                        return Self(pick: pick, dimension: d, anchor: pick.location ?? world, axis: -outward)
                    }
                }
            }
            guard cylinder else { return nil }
            let diameter = try await geometry.diameter(of: body.scene.solid, key: ref, source: .face)
            switch f.parameters {
            case .hole, .spurGear:
                let fields: [ModelInputError.Field] = [.diameter, .entranceDiameter, .gearBore, .gearHubDiameter]
                let matches = fields.compactMap { driver(f, $0) }.filter { abs($0.value - diameter) < 1e-6 }
                guard matches.count == 1 else { return nil }
                return Self(pick: pick, dimension: matches[0], anchor: point)
            case .extrude(let p):
                guard p.thinWallThickness == nil, p.pattern == nil, case .profile(let id)? = f.inputs.first,
                      let sketch = part.sketches[id], let row = features.first(where: { $0.id == id }),
                      case .sketch(let definition) = row.parameters,
                      let t = source.faceKeys.firstIndex(of: index) else { return nil }
                let sample = source.vertices[Int(source.indices[3 * t])]
                let delta = source.worldPoint(sample.position) - sketch.frame.origin
                let xy = Point2(simd_dot(delta, sketch.frame.xDirection), simd_dot(delta, sketch.frame.yDirection))
                let matches = sketch.solution.sketch.entities.filter { entity in
                    guard entity.contributesToProfile, case .circle(let c, let r) = entity.curve else { return false }
                    return abs(2 * r - diameter) < 1e-6 && abs(simd_length(xy - c) - r) < 1e-6
                }
                guard matches.count == 1, let circle = matches.first,
                      definition.entities.contains(where: { $0.id == circle.id }),
                      !row.inputs.contains(where: { if case .projectedEdge(_, _, circle.id) = $0 { return true }; return false })
                else { return nil }
                for c in definition.constraints where c.refs.contains(where: { $0.entityId == circle.id }) {
                    if c.kind == .lockCurve || c.kind == .equalRadius { return nil }
                    if c.kind == .radius, row.expressions.contains(where: { $0.field == .sketchDimension(.scalar(c.id)) }) {
                        return nil
                    }
                }
                let d = InlineSolidDimension(featureID: id, featureName: row.name, field: .diameter, title: "Diameter",
                                             value: diameter, kind: .length, formula: nil, scope: scope, circleID: circle.id)
                return Self(pick: pick, dimension: d, anchor: point)
            default: return nil
            }
        }
        return nil
    }
}

struct DirectFaceDrag {
    let edit: DirectFaceEdit
    private let projection: BodyPlacementHandles.ProjectedAxis
    var pixelsPerUnit: Double { projection.pixelDerivative / edit.scale }

    init?(edit: DirectFaceEdit, camera: Camera, start: CGPoint, size: CGSize) {
        guard let axis = edit.axis, size.width > 0, size.height > 0 else { return nil }
        if let formula = edit.dimension.formula,
           !Dimensions.isDimensionLiteral(formula.localized(), kind: .length, unit: formula.lengthUnit) { return nil }
        let matrix = ViewportClip.preciseTransform(camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center))
        let anchor = matrix * SIMD4(edit.anchor - camera.center, 1)
        guard let projection = BodyPlacementHandles.ProjectedAxis(start: start, anchor: anchor,
            step: matrix * SIMD4(axis, 0), size: size), projection.pixelDerivative > 0.05 else { return nil }
        let best = BodyPlacementHandles.Axis.allCases.compactMap {
            BodyPlacementHandles.ProjectedAxis(start: start, anchor: anchor, step: matrix * SIMD4($0.vector, 0), size: size)?.pixelDerivative
        }.max() ?? 0
        guard projection.pixelDerivative >= 0.05 * best else { return nil }
        self.edit = edit
        self.projection = projection
    }

    func depth(at point: CGPoint) -> Double? {
        guard let offset = projection.coordinate(at: point) else { return nil }
        let value = edit.dimension.value + edit.scale * offset
        return value.isFinite ? value : nil
    }
}

struct DirectDimensionLabel: View {
    @ObservedObject var document: SceneDocument
    let edit: DirectFaceEdit
    let camera: Camera
    let size: CGSize
    let style: WorkspaceStyle

    var body: some View {
        let matrix = camera.matrix(aspect: Float(size.width / max(1, size.height)), relativeTo: camera.center)
        if let point = ViewportClip.screenPoint(ViewportClip.preciseTransform(matrix) * SIMD4(edit.anchor - camera.center, 1),
                                                size: size, clipDepth: true), size.width > 190, size.height > 154 {
            let side: CGFloat = point.x > size.width * 0.62 ? -1 : 1
            let x = min(size.width - 91, max(91, point.x + side * 138))
            let y = min(size.height - 82, max(78, point.y + (point.y > 155 ? -72 : 72)))
            let label = CGPoint(x: x, y: y)
            let canDrag = DirectFaceDrag(edit: edit, camera: camera, start: point, size: size) != nil
            let value = edit.dimension.label(in: document.unit)
            ZStack {
                Canvas { context, _ in
                    var path = Path()
                    path.move(to: point)
                    path.addLine(to: CGPoint(x: point.x + side * 28, y: y))
                    path.addLine(to: label)
                    context.stroke(path, with: .color(.black.opacity(0.45)), lineWidth: 3)
                    context.stroke(path, with: .color(style.linear), lineWidth: 1.4)
                    let dot = Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
                    context.fill(dot, with: .color(style.linear))
                    context.stroke(dot, with: .color(.white), lineWidth: 1.2)
                }.allowsHitTesting(false)
                Button { document.beginInlineSolidDimension(edit.dimension) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(edit.dimension.title).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer()
                            Image(systemName: edit.dimension.formula == nil ? "pencil" : "function").foregroundStyle(style.linear)
                        }.font(.caption.weight(.medium))
                        Text(value).font(.system(.headline, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
                        if canDrag { Text("Drag face to resize").font(.caption2).foregroundStyle(.secondary) }
                    }.frame(width: 142, alignment: .leading).padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(style.linear.opacity(0.7)))
                        .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                }.buttonStyle(.plain).position(label)
                    .accessibilityLabel("Edit \(edit.dimension.title), \(value)")
                    .help("Edit \(edit.dimension.featureName)")
            }.frame(width: size.width, height: size.height)
        }
    }
}
