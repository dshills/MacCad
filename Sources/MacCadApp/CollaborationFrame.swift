import AppKit
import MacCadCore
import MacCadSketch
import simd

/// One immutable viewport per pin set. A picker must never read the live
/// camera, animation or selection after the designer starts marking.
@MainActor final class CollaborationFrame {
    typealias Object = MCPServer.Object
    enum Kind: String, CaseIterable, Sendable { case tap, circle, arrow }

    struct Mark: Sendable {
        let kind: Kind
        let points: [CGPoint]   // Top-left, normalized to the entire frozen drawable.
        let targetKind: SceneDocument.Pick.Kind
        init(kind: Kind, points: [CGPoint], targetKind: SceneDocument.Pick.Kind = .face) {
            self.kind = kind
            self.points = points
            self.targetKind = targetKind
        }
        var object: Object {
            var data: Object = ["kind": kind.rawValue, "points": points.map { ["x": $0.x, "y": $0.y] }]
            if kind == .tap { data["targetKind"] = targetKind.rawValue.lowercased() }
            return data
        }
    }

    struct Hit {
        let name: String, point: CGPoint, pick: SceneDocument.Pick
        let outline: CGPath
        var confirmed: Bool
        var meshNormal: SIMD3<Double>?
        var bodyID: CADID { pick.version.bodyId }

        /// Offset the badge so a narrow edge remains visible in both the UI and the agent image.
        func badge(in size: CGSize, avoiding badges: inout [CGRect]) -> CGRect {
            let p = CGPoint(x: point.x * size.width, y: point.y * size.height)
            var badge = CGRect.zero
            for i in 0..<16 {
                let angle = (CGFloat(i % 8) - 1) * .pi / 4
                let r: CGFloat = i < 8 ? 38 : 68
                let x = min(size.width - 16, max(16, p.x + cos(angle) * r))
                let y = min(size.height - 16, max(16, p.y + sin(angle) * r))
                badge = CGRect(x: x - 12, y: y - 12, width: 24, height: 24)
                if !badges.contains(where: { $0.intersects(badge) }) { break }
            }
            badges.append(badge.insetBy(dx: -3, dy: -3))
            return badge
        }

        var object: Object {
            var data: Object = ["bodyID": bodyID.description, "featureID": pick.version.featureId.description,
                                "name": name, "x": point.x, "y": point.y, "confirmed": confirmed,
                                "kind": pick.kind.rawValue.lowercased()]
            if !pick.key.isEmpty { data["reference"] = pick.key }
            if let p = pick.location { data["meshPointMM"] = [p.x, p.y, p.z] }
            if let n = meshNormal { data["meshNormal"] = [n.x, n.y, n.z] }
            return data
        }
    }

    let part: PartEvaluation
    let size: CGSize
    let transforms: [CADID: RigidTransform]
    var evaluation: UUID { part.evaluationID }
    var revision: UInt64 { part.package.manifest.revision }
    func contains(_ version: BodyVersion) -> Bool { scene.bodies.contains { $0.version == version } }
    private let scene: Scene
    private let isolated: Bool, exploded: Bool
    private var rendered: CGImage?

    init(document: SceneDocument) throws {
        guard let view = document.solidViewport, !document.showsSketchCanvas,
              !document.showsUncommittedGeometry else {
            throw MCPFailure("Return to the committed solid model to pin a part.")
        }
        let (snapshot, bodies) = try view.collaborationSnapshot()
        guard !bodies.isEmpty, view.bounds.width > 0, view.bounds.height > 0,
              bodies.allSatisfy({ document.part.active[$0.id] == $0.version }) else {
            throw MCPFailure("Wait for the model to finish updating before pinning.")
        }
        part = document.part
        size = view.bounds.size
        isolated = document.showsBodyIsolation
        exploded = document.isShowingExplodedView || document.showsStudioExplosion
        var motions = [CADID: MotorDrive.Motion](), offsets = [CADID: SIMD3<Double>]()
        var poses = [CADID: RigidTransform]()
        for body in snapshot.bodies {
            guard let id = body.id, body.offset != .zero || body.motion != nil else { continue }
            motions[id] = body.motion
            offsets[id] = body.offset
            var transform = body.motion?.transform ?? RigidTransform()
            transform.translation = body.offset
            poses[id] = transform
        }
        transforms = poses
        scene = Scene(snapshot: snapshot, bodies: bodies, motions: motions, offsets: offsets, size: size)
    }

    /// MacCad stores applied parameter values rather than a single active
    /// configuration ID. Retain the actual state and report all matching rows.
    private lazy var configurationIDs: [String] = part.package.manifest.configurations.compactMap { row in
        var staged = part.package.manifest
        guard (try? staged.applyConfiguration(row.id)) != nil, staged == part.package.manifest else { return nil }
        return row.id.description
    }

    var object: Object {
        let snap = scene.snapshot, camera = snap.camera
        func vector(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z] }
        var data: Object = ["revision": revision, "evaluationID": evaluation.uuidString,
                            "width": snap.viewportSize.width, "height": snap.viewportSize.height,
                            "origin": "topLeft", "coordinates": "normalized", "crop": [0,0,1,1],
                            "camera": ["centerMM": vector(camera.center), "radius": camera.radius, "scale": camera.scale,
                                       "projection": camera.projection.rawValue, "perspective": camera.perspectiveAmount,
                                       "azimuth": camera.orbitDegrees.x, "elevation": camera.orbitDegrees.y] as Object,
                            "isolated": isolated, "exploded": exploded, "visibleBodyCount": scene.bodies.count,
                            "matchingConfigurationIDs": configurationIDs]
        if isolated || scene.bodies.count != part.active.count {
            data["visibleBodyIDs"] = scene.bodies.map { $0.id.description }
        }
        data["blueprintSplit"] = snap.blueprintSplit
        if let cut = snap.section {
            data["section"] = ["originMM": vector(cut.origin), "normal": vector(cut.normal),
                               "keepPositive": cut.keepPositive] as Object
        }
        if !transforms.isEmpty {
            data["poses"] = scene.bodies.compactMap { body -> Object? in
                guard let transform = transforms[body.id] else { return nil }
                var row: Object = ["bodyID": body.id.description, "translationMM": vector(transform.translation)]
                if let turn = scene.motions[body.id], turn.angle != 0 {
                    row["pivotMM"] = vector(turn.pivot); row["axis"] = vector(turn.axis); row["angleRadians"] = turn.angle
                }
                return row
            }
        }
        return data
    }

    func preview(_ preset: BodyAppearancePreset, on ids: Set<CADID>) async throws -> CGImage {
        var preview = scene.snapshot
        for (index, body) in scene.snapshot.bodies.enumerated() {
            guard let id = body.id, ids.contains(id) else { continue }
            preview.bodies[index] = .init(mesh: body.mesh, color: body.color, preset: preset,
                                          offset: body.offset, motion: body.motion, id: id)
        }
        return try await ViewportPNG.image(preview, resolution: .viewport)
    }

    func image() async throws -> CGImage {
        if let rendered { return rendered }
        let image = try await ViewportPNG.image(scene.snapshot, resolution: .viewport)
        rendered = image
        return image
    }

    private func hit(_ sample: Sample, confirmed: Bool) -> Hit {
        let (point, pick) = sample
        let name = part.package.manifest.bodies.first { $0.id == pick.version.bodyId }?.name ?? "Body"
        var normal: SIMD3<Double>?
        let outline = scene.outline(pick, near: point, normal: &normal)
        return Hit(name: name, point: point, pick: pick, outline: outline, confirmed: confirmed, meshNormal: normal)
    }

    func resolve(_ mark: Mark) async throws -> [Hit] {
        guard (1...2048).contains(mark.points.count), mark.points.allSatisfy({
            (0...1).contains($0.x) && (0...1).contains($0.y)
        }) else { throw MCPFailure("Use 1–2048 points inside the frozen view.") }
        switch mark.kind {
        case .tap:
            guard let point = mark.points.first, let pick = scene.pick(point, kind: mark.targetKind) else { return [] }
            return [hit((point, pick), confirmed: true)]
        case .arrow:
            guard let a = mark.points.first, let b = mark.points.last, a != b else { return [] }
            var result = [Hit]()
            for p in [a,b] {
                guard let pick = scene.pick(p), !result.contains(where: { $0.pick == pick }) else { continue }
                result.append(hit((p, pick), confirmed: false))
            }
            return result
        case .circle:
            guard mark.points.count >= 3 else { return [] }
            let samples = Task.detached(priority: .userInitiated) { [scene] in scene.inside(mark.points) }
            let picked = await withTaskCancellationHandler { await samples.value } onCancel: { samples.cancel() }
            try Task.checkCancellation()
            return picked.map { hit($0, confirmed: false) }
        }
    }

    /// Explicit local Pin in Interactive. Reject stale, hidden and occluded
    /// selections, including navigator entries without a visible hit point.
    func selection(in document: SceneDocument) throws -> [Hit] {
        guard document.part.evaluationID == evaluation else { throw MCPFailure("Select the part again after rebuilding.") }
        var picks = document.picks
        if picks.isEmpty, let id = document.selectedBody, let version = part.active[id] {
            picks = [.init(kind: .body, version: version, key: "")]
        }
        guard (1...16).contains(picks.count) else { throw MCPFailure("Select 1–16 visible parts, faces or edges to pin.") }
        return try picks.map { pick in
            guard let sample = scene.locate(pick) else { throw MCPFailure("The selection is hidden or outside this view. Tap a visible surface to pin it.") }
            return hit(sample, confirmed: true)
        }
    }

    private typealias Sample = (CGPoint, SceneDocument.Pick)
    private struct Scene: Sendable {
        let snapshot: ViewportPNG.Snapshot, bodies: [EvaluatedBody]
        let motions: [CADID: MotorDrive.Motion], offsets: [CADID: SIMD3<Double>]
        let size: CGSize
        var divider: ViewportDivider? { ViewportDivider(snapshot.blueprintSplit, drawableWidth: Int(snapshot.viewportSize.width)) }

        func pick(_ point: CGPoint, kind: SceneDocument.Pick.Kind = .face) -> SceneDocument.Pick? {
            guard (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
            let cursor = SIMD2(Float(point.x * size.width), Float((1 - point.y) * size.height))
            if case .solid(let hit)? = ViewportPick.findSelection(
                point: cursor, size: size, camera: snapshot.camera, bodies: bodies, kind: kind,
                split: snapshot.blueprintSplit, section: snapshot.section, sectionSurfaces: snapshot.sectionGeometry?.surfaces ?? [],
                persistentEdgesOnly: true, persistentVerticesOnly: true, drawableSize: snapshot.viewportSize,
                radius: kind == .edge || kind == .vertex ? 5 : 0, motions: motions, displayedOffsets: offsets
            ) {
                if hit.kind == .face && hit.key.isEmpty {
                    return .init(kind: .body, version: hit.version, key: "", location: hit.location)
                }
                return hit
            }
            // A filled cut cap can identify a solid but has no editable face.
            return kind == .face && snapshot.section != nil ? pick(point, kind: .body) : nil
        }

        /// A closed stroke suggests a bounded, representative set of visible
        /// bodies. Validate every candidate through the depth-aware native picker.
        func inside(_ points: [CGPoint]) -> [Sample] {
            let path = CGMutablePath()
            path.addLines(between: points); path.closeSubpath()
            let bounds = path.boundingBoxOfPath
            guard bounds.width > 0, bounds.height > 0 else { return [] }
            var seen = Set<CADID>(), result: [Sample] = []
            func probe(_ p: CGPoint) {
                guard path.contains(p, using: .evenOdd), let hit = pick(p, kind: .body),
                      seen.insert(hit.version.bodyId).inserted else { return }
                result.append((p, hit))
            }
            probe(CGPoint(x: bounds.midX, y: bounds.midY))
            // Small pins and teeth can fall between grid samples. Seed the
            // search with projected bounds centers, then verify actual depth
            // at each pixel. An obscured center never authorizes the body.
            var probes = 0
            for blueprint in divider == nil ? [false] : [false, true] {
                let matrix = projection(blueprint: blueprint)
                for body in bodies where !seen.contains(body.id) {
                    if result.count >= 16 || Task.isCancelled { return result }
                    if probes == 32 { break }
                    let geometry = body.scene.properties
                    let center = moved((geometry.minimum + geometry.maximum) / 2, body: body.id)
                    let clip = matrix * SIMD4(center - snapshot.camera.center, 1)
                    guard let p = ViewportClip.screenPoint(clip, size: .init(width: 1, height: 1), clipDepth: true),
                          bounds.contains(p), (divider?.isBlueprint(atX: p.x, width: 1) ?? false) == blueprint else { continue }
                    probes += 1
                    probe(p)
                }
            }
            for y in 0..<11 {
                for x in 0..<11 {
                    if result.count >= 16 || Task.isCancelled { return result }
                    probe(CGPoint(x: bounds.minX + bounds.width * (CGFloat(x) + 0.5) / 11,
                                  y: bounds.minY + bounds.height * (CGFloat(y) + 0.5) / 11))
                }
            }
            return result
        }

        private func projection(blueprint: Bool) -> simd_double4x4 {
            let camera = snapshot.camera
            let aspect = Float(snapshot.viewportSize.width / snapshot.viewportSize.height)
            return ViewportClip.preciseTransform(camera.matrix(aspect: aspect, projection: blueprint ? .orthographic : nil,
                                                               relativeTo: camera.center))
        }

        private func moved(_ world: SIMD3<Double>, body: CADID) -> SIMD3<Double> {
            var point = world
            if let m = motions[body], m.angle != 0 {
                point = m.pivot + simd_quatd(angle: m.angle, axis: m.axis).act(world - m.pivot)
            }
            return point + (offsets[body] ?? .zero)
        }

        func locate(_ selected: SceneDocument.Pick) -> Sample? {
            guard let body = bodies.first(where: { $0.version == selected.version }) else { return nil }
            let mesh = body.scene.mesh
            let projections = divider == nil ? [projection(blueprint: false)] : [projection(blueprint: false), projection(blueprint: true)]
            func check(_ world: SIMD3<Double>) -> Sample? {
                for matrix in projections {
                    let clip = matrix * SIMD4(world - snapshot.camera.center, 1)
                    guard let p = ViewportClip.screenPoint(clip, size: CGSize(width: 1, height: 1), clipDepth: true),
                          let actual = pick(p, kind: selected.kind), actual == selected else { continue }
                    return (p, actual)
                }
                return nil
            }
            if let location = selected.location, let value = check(location) { return value }
            func sample(_ local: SIMD3<Double>) -> Sample? { check(moved(mesh.origin + local, body: body.id)) }
            switch selected.kind {
            case .body, .face:
                if selected.kind == .body, let center = sample(.zero) { return center }
                let key = mesh.faceReferences.first(where: { $0.value == selected.key })?.key ?? selected.meshOrdinal
                let candidates = mesh.faceKeys.indices.filter { selected.kind == .body || mesh.faceKeys[$0] == key }
                for i in stride(from: 0, to: candidates.count, by: max(1, (candidates.count + 39) / 40)) {
                    let index = candidates[i] * 3
                    let a = mesh.vertices[Int(mesh.indices[index])].position
                    let b = mesh.vertices[Int(mesh.indices[index + 1])].position
                    let c = mesh.vertices[Int(mesh.indices[index + 2])].position
                    if let found = sample((a + b + c) / 3) { return found }
                }
            case .edge:
                if let edge = mesh.edges.first(where: { mesh.edgeReferences[$0.key] == selected.key }) {
                    let points = mesh.edgePoints[edge.points]
                    for (a,b) in zip(points,points.dropFirst()).prefix(16) {
                        if let found = sample((a+b)/2) { return found }
                    }
                }
            case .vertex:
                for (i,p) in mesh.corners.enumerated() where mesh.vertexReferences[UInt32(i)] == selected.key {
                    if let found = sample(p) { return found }
                }
            }
            return nil
        }

        /// Reuse the renderer's frustum and the picker’s Blueprint/section
        /// clipping policy. Trace only boundary edges of a selected mesh face.
        func outline(_ pick: SceneDocument.Pick, near p: CGPoint, normal: inout SIMD3<Double>?) -> CGPath {
            let path = CGMutablePath()
            guard let body = bodies.first(where: { $0.version == pick.version }) else { return path }
            let mesh = body.scene.mesh
            let blueprint = divider?.isBlueprint(atX: p.x, width: 1) ?? false
            let matrix = projection(blueprint: blueprint)
            var planes = ViewportClip.frustum
            if let divider {
                let x = 2 * divider.fraction - 1
                planes.append(blueprint ? SIMD4(1,0,0,-x) : SIMD4(-1,0,0,x))
            }
            if let section = snapshot.section, divider == nil || blueprint {
                planes.append(matrix.inverse.transpose * section.equation(relativeTo: snapshot.camera.center))
            }
            let unit = CGSize(width: 1, height: 1)
            func projected(_ point: SIMD3<Double>) -> SIMD4<Double> {
                matrix * SIMD4(moved(mesh.origin + point, body: body.id) - snapshot.camera.center, 1)
            }
            func line(_ a: SIMD3<Double>, _ b: SIMD3<Double>) {
                guard let (start,end) = ViewportClip.segment(projected(a), projected(b), against: planes),
                      let first = ViewportClip.screenPoint(start, size: unit),
                      let last = ViewportClip.screenPoint(end, size: unit) else { return }
                path.move(to: first); path.addLine(to: last)
            }
            if pick.kind == .face, let key = pick.meshOrdinal ?? mesh.faceReferences.first(where: { $0.value == pick.key })?.key {
                var boundary = Set<SIMD2<UInt32>>()
                // The normal is display evidence only. Resolve it on the same
                // visible triangle as the frozen point, never as a reference key.
                let motion = motions[body.id]
                let rotation = motion.map { simd_quatd(angle: $0.angle, axis: $0.axis) }
                let origin = moved(mesh.origin, body: body.id)
                let local = pick.location.map { point in rotation?.inverse.act(point - origin) ?? (point - origin) }
                var nearest = Double.infinity
                for i in mesh.faceKeys.indices where mesh.faceKeys[i] == key {
                    if let local {
                        let a = mesh.vertices[Int(mesh.indices[3*i])].position
                        let b = mesh.vertices[Int(mesh.indices[3*i+1])].position
                        let c = mesh.vertices[Int(mesh.indices[3*i+2])].position
                        let n = simd_cross(b-a, c-a), length = simd_length(n)
                        let distance = length > 0 ? abs(simd_dot(local-a, n)) / length : .infinity
                        if distance < nearest,
                           simd_dot(n, simd_cross(b-a, local-a)) >= 0,
                           simd_dot(n, simd_cross(c-b, local-b)) >= 0,
                           simd_dot(n, simd_cross(a-c, local-c)) >= 0 {
                            nearest = distance
                            normal = rotation?.act(n / length) ?? n / length
                        }
                    }
                    for side in 0..<3 {
                        let a = mesh.indices[3*i + side], b = mesh.indices[3*i + (side+1)%3]
                        let edge = SIMD2(min(a,b),max(a,b))
                        if !boundary.insert(edge).inserted { boundary.remove(edge) }
                    }
                }
                for edge in boundary {
                    line(mesh.vertices[Int(edge.x)].position, mesh.vertices[Int(edge.y)].position)
                }
            } else if pick.kind != .vertex {
                for edge in mesh.edges where pick.kind == .body || mesh.edgeReferences[edge.key] == pick.key {
                    let points = mesh.edgePoints[edge.points]
                    for (a,b) in zip(points,points.dropFirst()) { line(a,b) }
                }
            }
            return path
        }
    }

    func annotatedPNG(marks: [Mark], hits: [Hit]) async throws -> Data {
        let image = try await image()
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let ink = NSColor(srgbRed: 0.04, green: 0.09, blue: 0.14, alpha: 1)
        let cyan = NSColor(srgbRed: 0.32, green: 0.93, blue: 0.9, alpha: 1)
        let gold = NSColor(srgbRed: 1, green: 0.76, blue: 0.35, alpha: 1)
        return try mcpRenderPNG(width: image.width, height: image.height) { c in
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            var projection = CGAffineTransform(a: w, b: 0, c: 0, d: -h, tx: 0, ty: h)
            let scale = w / size.width
            c.setLineCap(.round); c.setLineJoin(.round)
            func stroke(_ path: CGPath, _ color: NSColor) {
                for (paint, thickness) in [(ink, 4.0), (color, 2.0)] {
                    c.addPath(path); c.setLineWidth(scale * thickness); c.setStrokeColor(paint.cgColor); c.strokePath()
                }
            }
            for hit in hits {
                if let path = hit.outline.copy(using: &projection) { stroke(path, hit.confirmed ? cyan : gold) }
            }
            for mark in marks where mark.points.count > 1 {
                let path = CGMutablePath()
                path.addLines(between: mark.points.map { $0.applying(projection) })
                if mark.kind == .circle { path.closeSubpath() }
                if mark.kind == .arrow, let start = mark.points.first?.applying(projection),
                   let end = mark.points.last?.applying(projection) {
                    let angle = atan2(start.y-end.y,start.x-end.x)
                    for a in [angle - 0.46,angle + 0.46] {
                        path.move(to: end); path.addLine(to: CGPoint(x: end.x + 14*scale*cos(a), y: end.y + 14*scale*sin(a)))
                    }
                }
                stroke(path, gold)
            }
            var badges: [CGRect] = [], number = 0
            for hit in hits {
                let point = hit.point.applying(projection)
                let badge = hit.badge(in: size, avoiding: &badges)
                let rect = badge.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: h))
                let pointer = CGMutablePath()
                pointer.move(to: point)
                pointer.addLine(to: CGPoint(x: rect.midX, y: rect.midY))
                let color = hit.confirmed ? cyan : gold
                stroke(pointer, color)
                c.setFillColor(color.cgColor); c.fillEllipse(in: rect)
                c.setStrokeColor(ink.cgColor); c.setLineWidth(2*scale); c.strokeEllipse(in: rect)
                if hit.confirmed { number += 1 }
                mcpDrawLabel(hit.confirmed ? String(number) : "?", in: rect.insetBy(dx: 0, dy: 4*scale),
                             font: .systemFont(ofSize: 13*scale, weight: .bold), color: ink, align: .center)
            }
        }
    }
}
