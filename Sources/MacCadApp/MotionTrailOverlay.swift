import SwiftUI
import MacCadCore
import MacCadSketch
import simd

private let trailInk = Color(red: 0.045, green: 0.074, blue: 0.109)

private func projectedPath<S: Sequence>(_ points: S, into path: inout Path, project: (S.Element) -> CGPoint?) {
    var connected = false
    for item in points {
        guard let q = project(item) else { connected = false; continue }
        if connected { path.addLine(to: q) } else { path.move(to: q) }
        connected = true
    }
}

private func strokeHighlighted(_ path: Path, in context: GraphicsContext, color: Color,
                               haloOpacity: Double, haloWidth: CGFloat, lineWidth: CGFloat) {
    context.stroke(path, with: .color(trailInk.opacity(haloOpacity)), lineWidth: haloWidth)
    context.stroke(path, with: .color(color), lineWidth: lineWidth)
}

private func drawTrailDot(in context: GraphicsContext, at p: CGPoint, radius: CGFloat, fill: Color, stroke: Color, lineWidth: CGFloat = 1.5) {
    let dot = Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
    context.fill(dot, with: .color(fill)); context.stroke(dot, with: .color(stroke), lineWidth: lineWidth)
}

/// Native display edges follow the same rigid transforms as the viewport.
/// Cache the study in world coordinates so orbiting only reprojects points.
struct MotionTrailOverlay: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var camera: ViewportCamera
    let drive: MotorDrive.Resolved, bodyID: CADID
    @State private var study: Study?

    private struct Selection: Equatable { let evaluation: UUID; let body: CADID; let drive: MotorDrive }

    var body: some View {
        let key = Selection(evaluation: document.part.evaluationID, body: bodyID, drive: drive.drive)
        let lens = camera.value, fraction = document.motorFraction, ghosts = document.simulationGhosts
        let gap = document.simulationGapMM, pose = document.motorPose
        Canvas { context, size in
            guard let study, size.width > 1, size.height > 1, let motion = pose[bodyID] else { return }
            let matrix = lens.matrix(aspect: Float(size.width / size.height), relativeTo: lens.center)
            func project(_ p: SIMD3<Double>) -> CGPoint? { lens.screenPoint(p, matrix: matrix, size: size) }
            func outline(_ lines: [[SIMD3<Double>]], _ pose: MotorDrive.Motion) -> Path {
                let rotation = simd_quatd(angle: pose.angle, axis: pose.axis)
                var path = Path()
                for edge in lines { projectedPath(edge, into: &path) { project(rotation.act($0 - pose.pivot) + pose.pivot + pose.translation) } }
                return path
            }
            let accent = Color(red: 0.26, green: 0.9, blue: 0.77)
            let now = study.location(motion), last = Int(fraction * Double(study.samples.count - 1))
            if ghosts {
                // During a Geneva dwell, skip duplicated poses and retain
                // the last distinct positions from the indexing interval.
                var previous = now, count = 0
                for sample in study.samples.prefix(last).reversed() {
                    let position = study.location(sample)
                    guard simd_distance(position, previous) >= study.spacing else { continue }
                    context.stroke(outline(study.edges, sample), with: .color(accent.opacity([0.42, 0.25, 0.13][count])), lineWidth: 1)
                    previous = position; count += 1
                    if count == 3 { break }
                }
            }
            var history = Path()
            projectedPath(study.samples.prefix(last + 1).map(study.location) + [now], into: &history, project: project)
            if let p = project(now) {
                strokeHighlighted(history, in: context, color: accent, haloOpacity: 0.65, haloWidth: 4.5, lineWidth: 2)
                drawTrailDot(in: context, at: p, radius: 4, fill: accent, stroke: trailInk)
            }
            if let gap, let roller = study.roller, let contact = pose[roller.id] {
                let touch = gap <= 1e-7, color = touch ? Color(red: 1, green: 0.76, blue: 0.35) : accent
                strokeHighlighted(outline(roller.edges, contact), in: context, color: color, haloOpacity: 0.75, haloWidth: 4, lineWidth: 2)
                if let pin = project(Study.transform(roller.center, by: contact)) {
                    let label = touch ? "Slot contact" : "Gap \(gap.formatted(.number.precision(.fractionLength(0...4)))) mm"
                    let text = context.resolve(Text(label).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(color))
                    let bounds = text.measure(in: size), w = bounds.width + 18, h = bounds.height + 10
                    guard w + 16 < size.width, h + 16 < size.height else { return }
                    let box = CGRect(x: min(size.width - w - 8, max(8, pin.x + (pin.x < size.width / 2 ? 35 : -w - 35))),
                                     y: min(size.height - h - 8, max(8, pin.y + (pin.y > 66 ? -56 : 36))), width: w, height: h)
                    let center = CGPoint(x: box.midX, y: box.midY)
                    context.stroke(Path { $0.move(to: pin); $0.addLine(to: center) },
                                   with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    let badge = Path(roundedRect: box, cornerRadius: 7)
                    context.fill(badge, with: .color(trailInk.opacity(0.94)))
                    context.stroke(badge, with: .color(color.opacity(0.7)), lineWidth: 1)
                    context.draw(text, at: center)
                }
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
        .onChange(of: key, initial: true) { _, _ in study = Study(part: document.part, drive: drive, id: bodyID) }
    }

    private struct Study {
        typealias V = SIMD3<Double>
        let anchor: V, spacing: Double, edges: [[V]], roller: (id: CADID, center: V, edges: [[V]])?, samples: [MotorDrive.Motion]

        init?(part: PartEvaluation, drive: MotorDrive.Resolved, id: CADID) {
            func visible(_ id: CADID) -> EvaluatedBody? {
                guard part.package.manifest.bodies.contains(where: { $0.id == id && $0.visible }),
                      let version = part.active[id] else { return nil }
                return part.assembledBody(version)
            }
            guard let body = visible(id), let start = drive.pose(at: 0)[id] else { return nil }
            let mesh = body.scene.mesh, box = body.scene.properties
            let center = (box.minimum + box.maximum) / 2, scale = max(0.001, (box.maximum - box.minimum).max())
            let step = drive.steps.first { $0.stage.members.contains(id) }
            if step?.stage.kind.linear == true || simd_length(simd_cross(center - start.pivot, start.axis)) > 0.2 * scale {
                anchor = center
            } else {
                // A coaxial wheel's center is stationary. Trace a real point
                // on its rim, including the axial offset from the drive pivot.
                var point = center, best = 0.0
                for local in mesh.edgePoints {
                    let world = mesh.worldPoint(local)
                    let distance = simd_length_squared(simd_cross(world - start.pivot, start.axis))
                    if distance > best { best = distance; point = world }
                }
                anchor = point
            }
            spacing = scale * 0.075; edges = Self.lines(mesh)
            samples = (0...120).compactMap { drive.pose(at: Double($0) / 120)[id] }
            roller = drive.steps.compactMap({ $0.stage.contact?.roller }).first.flatMap(visible).map {
                ($0.id, ($0.scene.properties.maximum + $0.scene.properties.minimum) / 2, Self.lines($0.scene.mesh))
            }
        }

        static func lines(_ mesh: DisplayMesh) -> [[V]] {
            // Keep redraw cost bounded even for imported solids.
            let edges = mesh.edges.filter { $0.role == .feature && $0.points.count > 1 }
            let stride = max(1, (edges.count + 191) / 192)
            return Swift.stride(from: 0, to: edges.count, by: stride).map { i in
                let range = edges[i].points, n = min(range.count - 1, edges.count > 60 ? 8 : 36)
                return (0...n).map { k in mesh.worldPoint(mesh.edgePoints[range.lowerBound + (range.count - 1) * k / n]) }
            }
        }

        static func transform(_ point: V, by motion: MotorDrive.Motion) -> V {
            simd_quatd(angle: motion.angle, axis: motion.axis).act(point - motion.pivot) + motion.pivot + motion.translation
        }

        func location(_ pose: MotorDrive.Motion) -> V { Self.transform(anchor, by: pose) }
    }
}

/// Reproject the inspector's cached travel sweep without resolving it as the camera moves.
struct SuspensionTrailOverlay: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var camera: ViewportCamera

    var body: some View {
        let lens = camera.value, sweep = document.suspensionSweep, pose = document.suspensionMarkers
        Canvas { context, size in
            guard let pose, !sweep.isEmpty, size.width > 1, size.height > 1 else { return }
            let matrix = lens.matrix(aspect: Float(size.width / size.height), relativeTo: lens.center)
            func project(_ p: SIMD3<Double>) -> CGPoint? { lens.screenPoint(p, matrix: matrix, size: size) }
            drawAxle(pose, context: &context, size: size, project: project)
            for right in [true, false] {
                let color = right ? Color.mint : Color.orange, current = right ? pose.positive : pose.negative
                for key in [\SuspensionStudy.Corner.wheelCenter, \.steeringArm, \.damperEye, \.rockerInput] {
                    var line = Path()
                    projectedPath(sweep, into: &line) { project((right ? $0.positive : $0.negative)[keyPath: key]) }
                    strokeHighlighted(line, in: context, color: color, haloOpacity: 0.85, haloWidth: 4, lineWidth: 2)
                    if let p = project(current[keyPath: key]) { drawTrailDot(in: context, at: p, radius: 3.5, fill: color, stroke: trailInk) }
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func drawAxle(_ pose: SuspensionStudy.Pose, context: inout GraphicsContext, size: CGSize,
                          project: (SIMD3<Double>) -> CGPoint?) {
        let g = pose.geometry, center = g.rollCenter.flatMap(project)
        let maxForce = max(1, abs(pose.positive.wheelForceN), abs(pose.negative.wheelForceN))
        for (patch, corner, color) in [(g.positivePatch, pose.positive, Color.mint), (g.negativePatch, pose.negative, Color.orange)] {
            guard let start = project(patch) else { continue }
            if let center, abs(center.x) < size.width * 4, abs(center.y) < size.height * 4 {
                let line = Path { $0.move(to: start); $0.addLine(to: center) }
                context.stroke(line, with: .color(trailInk.opacity(0.75)), lineWidth: 3)
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }
            let length = simd_distance(patch, corner.wheelCenter) * corner.wheelForceN / maxForce
            guard let tip = project(patch + SIMD3(0, 0, length)) else { continue }
            let dx = tip.x - start.x, dy = tip.y - start.y, span = hypot(dx, dy)
            guard span >= 4 else { continue }
            let u = min(8, span * 0.6) / span
            let vector = Path {
                $0.move(to: start); $0.addLine(to: tip)
                for side: CGFloat in [-0.5, 0.5] {
                    $0.move(to: tip); $0.addLine(to: CGPoint(x: tip.x - u * (dx + side * dy), y: tip.y - u * (dy - side * dx)))
                }
            }
            strokeHighlighted(vector, in: context, color: color, haloOpacity: 1, haloWidth: 5, lineWidth: 2.5)
        }
        if let c = center, CGRect(origin: .zero, size: size).contains(c) {
            drawTrailDot(in: context, at: c, radius: 5, fill: trailInk, stroke: .white, lineWidth: 2)
        }
    }
}

struct SequenceTrailOverlay: View {
    @ObservedObject var camera:ViewportCamera
    let study:MotionSequence.Study
    let angle:Double
    let box:Bool

    var body:some View {
        let lens = camera.value
        Canvas { ctx, size in
            guard size.height > 1, size.width > 1 else { return }
            let matrix = lens.matrix(aspect:Float(size.width/size.height), relativeTo:lens.center)
            func project(_ point:SIMD3<Double>) -> CGPoint? { lens.screenPoint(point,matrix:matrix,size:size) }
            let tint = Color(red:0.32,green:0.97,blue:0.8)
            let lo = study.minimum, hi = study.maximum
            if box {
                let corners = (0..<8).map { i in
                    SIMD3<Double>(i&1 == 0 ? lo.x:hi.x,i&2 == 0 ? lo.y:hi.y,i&4 == 0 ? lo.z:hi.z)
                }
                for i in 0..<8 {
                    for j in [1,2,4] where i&j == 0 {
                        if let a = project(corners[i]), let b = project(corners[i+j]) {
                            var p = Path()
                            p.move(to:a)
                            p.addLine(to:b)
                            ctx.stroke(p,with:.color(.orange.opacity(0.8)),style:StrokeStyle(lineWidth:1.5,dash:[5,4]))
                        }
                    }
                }
            }
            var trace = Path()
            projectedPath(study.samples.lazy.map(\.point),into:&trace,project:project)
            strokeHighlighted(trace,in:ctx,color:tint,haloOpacity:0.72,haloWidth:5,lineWidth:2)
            let t = angle == 360 ? 360 : angle.truncatingRemainder(dividingBy:360)
            let index = Int(((t < 0 ? t+360:t)/360 * Double(study.samples.count-1)).rounded())
            if let pos = project(study.samples[index].point) {
                drawTrailDot(in:ctx,at:pos,radius:5,fill:tint,stroke:trailInk)
            }
        }.allowsHitTesting(false)
    }
}
