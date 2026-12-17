import SwiftUI
import MacCadCore
import MacCadSketch
import simd

/// Native display edges follow the same rigid transforms as the viewport.
/// Cache the study in world coordinates so orbiting only reprojects points.
struct MotionTrailOverlay: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var camera: ViewportCamera
    let drive: MotorDrive.Resolved
    let bodyID: CADID
    @State private var study: Study?

    private struct Selection: Equatable {
        let evaluation: UUID
        let body: CADID
        let drive: MotorDrive
    }

    var body: some View {
        let key = Selection(evaluation:document.part.evaluationID, body:bodyID, drive:drive.drive)
        let lens = camera.value
        let fraction = document.motorFraction
        let ghosts = document.simulationGhosts
        let gap = document.simulationGapMM
        let pose = document.motorPose
        Canvas { context, size in
            guard let study, size.width > 1, size.height > 1, let motion = pose[bodyID] else { return }
            let matrix = lens.matrix(aspect:Float(size.width/size.height), relativeTo:lens.center)
            func project(_ p: SIMD3<Double>) -> CGPoint? {
                lens.screenPoint(p,matrix:matrix,size:size)
            }
            func outline(_ lines: [[SIMD3<Double>]], _ pose: MotorDrive.Motion) -> Path {
                let rotation = simd_quatd(angle:pose.angle,axis:pose.axis)
                var path = Path()
                for edge in lines {
                    var connected = false
                    for p in edge {
                        let position = rotation.act(p-pose.pivot) + pose.pivot + pose.translation
                        guard let q = project(position) else { connected = false; continue }
                        if connected { path.addLine(to:q) } else { path.move(to:q) }
                        connected = true
                    }
                }
                return path
            }
            let accent = Color(red:0.26, green:0.9, blue:0.77)
            let ink = Color(red:0.045, green:0.074, blue:0.109)
            let now = study.location(motion)
            let last = Int(fraction * Double(study.samples.count - 1))
            if ghosts {
                // During a Geneva dwell, skip duplicated poses and retain
                // the last distinct positions from the indexing interval.
                var previous = now
                var count = 0
                for sample in study.samples.prefix(last).reversed() {
                    let position = study.location(sample)
                    guard simd_distance(position,previous) >= study.spacing else { continue }
                    let shape = outline(study.edges,sample)
                    let opacity = [0.42,0.25,0.13][count]
                    context.stroke(shape, with:.color(accent.opacity(opacity)), lineWidth:1)
                    previous = position
                    count += 1
                    if count == 3 { break }
                }
            }
            var history = Path()
            var connected = false
            for sample in study.samples.prefix(last+1) {
                guard let p = project(study.location(sample)) else { connected = false; continue }
                if connected { history.addLine(to:p) } else { history.move(to:p) }
                connected = true
            }
            if let p = project(now) {
                if connected { history.addLine(to:p) }
                context.stroke(history, with:.color(ink.opacity(0.65)), lineWidth:4.5)
                context.stroke(history, with:.color(accent), lineWidth:2)
                let marker = Path(ellipseIn:CGRect(x:p.x-4,y:p.y-4,width:8,height:8))
                context.fill(marker, with:.color(accent))
                context.stroke(marker, with:.color(ink), lineWidth:1.5)
            }
            if let gap, let roller = study.roller, let contact = pose[roller.id] {
                let edge = outline(roller.edges,contact)
                let touch = gap <= 1e-7
                let color = touch ? Color(red:1,green:0.76,blue:0.35) : accent
                context.stroke(edge, with:.color(ink.opacity(0.75)), lineWidth:4)
                context.stroke(edge, with:.color(color), lineWidth:2)
                if let pin = project(Study.transform(roller.center,by:contact)) {
                    let value = gap.formatted(.number.precision(.fractionLength(0...4)))
                    let label = touch ? "Slot contact" : "Gap \(value) mm"
                    let text = context.resolve(Text(label).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(color))
                    let bounds = text.measure(in:size)
                    let w = bounds.width+18, h = bounds.height+10
                    guard w+16 < size.width, h+16 < size.height else { return }
                    let x = min(size.width-w-8,max(8,pin.x+(pin.x < size.width/2 ? 35 : -w-35)))
                    let y = min(size.height-h-8,max(8,pin.y+(pin.y > 66 ? -56 : 36)))
                    let box = CGRect(x:x,y:y,width:w,height:h)
                    var leader = Path()
                    leader.move(to:pin)
                    leader.addLine(to:CGPoint(x:box.midX,y:box.midY))
                    context.stroke(leader, with:.color(color), style:StrokeStyle(lineWidth:1,dash:[3,2]))
                    let badge = Path(roundedRect:box,cornerRadius:7)
                    context.fill(badge, with:.color(ink.opacity(0.94)))
                    context.stroke(badge, with:.color(color.opacity(0.7)), lineWidth:1)
                    context.draw(text, at:CGPoint(x:box.midX,y:box.midY))
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of:key, initial:true) { _, _ in
            study = Study(part:document.part, drive:drive, id:bodyID)
        }
    }

    private struct Study {
        typealias V = SIMD3<Double>
        let anchor: V
        let spacing: Double
        let edges: [[V]]
        let roller: (id:CADID, center:V, edges:[[V]])?
        let samples: [MotorDrive.Motion]

        init?(part: PartEvaluation, drive: MotorDrive.Resolved, id: CADID) {
            func visible(_ id: CADID) -> EvaluatedBody? {
                guard part.package.manifest.bodies.contains(where:{ $0.id == id && $0.visible }),
                      let version = part.active[id] else { return nil }
                return part.assembledBody(version)
            }
            guard let body = visible(id), let start = drive.pose(at:0)[id] else { return nil }
            let mesh = body.scene.mesh, box = body.scene.properties
            let center = (box.minimum + box.maximum)/2
            let scale = max(0.001,(box.maximum-box.minimum).max())
            let step = drive.steps.first { $0.stage.members.contains(id) }
            let offAxis = simd_length(simd_cross(center - start.pivot,start.axis))
            if step?.stage.kind.linear == true || offAxis > 0.2*scale {
                anchor = center
            } else {
                // A coaxial wheel's center is stationary. Trace a real point
                // on its rim, including the axial offset from the drive pivot.
                var point = center, best = 0.0
                for local in mesh.edgePoints {
                    let world = mesh.worldPoint(local)
                    let distance = simd_length_squared(simd_cross(world-start.pivot,start.axis))
                    if distance > best { best = distance; point = world }
                }
                anchor = point
            }
            spacing = scale*0.075
            edges = Self.lines(mesh)
            samples = (0...120).compactMap { drive.pose(at:Double($0)/120)[id] }
            if let pin = drive.steps.compactMap({ $0.stage.contact?.roller }).first, let b = visible(pin) {
                let bounds = b.scene.properties
                roller = (pin,(bounds.maximum+bounds.minimum)/2,Self.lines(b.scene.mesh))
            } else { roller = nil }
        }

        static func lines(_ mesh: DisplayMesh) -> [[V]] {
            // Keep redraw cost bounded even for imported solids.
            let edges = mesh.edges.filter { $0.role == .feature && $0.points.count > 1 }
            let stride = max(1,(edges.count+191)/192)
            return Swift.stride(from:0,to:edges.count,by:stride).map { i in
                let range = edges[i].points
                let n = min(range.count-1, edges.count > 60 ? 8 : 36)
                return (0...n).map { k in
                    let j = range.lowerBound + (range.count-1)*k/n
                    return mesh.worldPoint(mesh.edgePoints[j])
                }
            }
        }

        static func transform(_ point: V, by motion: MotorDrive.Motion) -> V {
            let rotation = simd_quatd(angle:motion.angle,axis:motion.axis)
            return rotation.act(point-motion.pivot) + motion.pivot + motion.translation
        }

        func location(_ pose: MotorDrive.Motion) -> V { Self.transform(anchor,by:pose) }
    }
}

/// Reproject the inspector's cached travel sweep without resolving it as the camera moves.
struct SuspensionTrailOverlay: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var camera: ViewportCamera

    var body: some View {
        let lens = camera.value
        let sweep = document.suspensionSweep
        let pose = document.suspensionMarkers
        Canvas { context, size in
            guard let pose, !sweep.isEmpty, size.width > 1, size.height > 1 else { return }
            let matrix = lens.matrix(aspect: Float(size.width / size.height), relativeTo: lens.center)
            let ink = Color(red: 0.045, green: 0.074, blue: 0.109)
            drawAxle(pose, context: &context, lens: lens, matrix: matrix, size: size, ink: ink)
            for right in [true, false] {
                let color = right ? Color.mint : Color.orange
                let current = right ? pose.positive : pose.negative
                for key in [\SuspensionStudy.Corner.wheelCenter, \.steeringArm, \.damperEye, \.rockerInput] {
                    var line = Path()
                    var start = true
                    for sample in sweep {
                        let corner = right ? sample.positive : sample.negative
                        guard let p = lens.screenPoint(corner[keyPath: key], matrix: matrix, size: size) else {
                            start = true
                            continue
                        }
                        if start { line.move(to: p) } else { line.addLine(to: p) }
                        start = false
                    }
                    context.stroke(line, with: .color(ink.opacity(0.85)), lineWidth: 4)
                    context.stroke(line, with: .color(color), lineWidth: 2)
                    if let p = lens.screenPoint(current[keyPath: key], matrix: matrix, size: size) {
                        let dot = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
                        context.fill(dot, with: .color(color))
                        context.stroke(dot, with: .color(ink), lineWidth: 1.5)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawAxle(_ pose: SuspensionStudy.Pose, context: inout GraphicsContext, lens: Camera,
                          matrix: simd_float4x4, size: CGSize, ink: Color) {
        let g = pose.geometry
        let center = g.rollCenter.flatMap { lens.screenPoint($0, matrix: matrix, size: size) }
        let maxForce = max(1, abs(pose.positive.wheelForceN), abs(pose.negative.wheelForceN))
        for (patch, corner, color) in [(g.positivePatch, pose.positive, Color.mint), (g.negativePatch, pose.negative, Color.orange)] {
            guard let start = lens.screenPoint(patch, matrix: matrix, size: size) else { continue }
            if let center, abs(center.x) < size.width * 4, abs(center.y) < size.height * 4 {
                var line = Path()
                line.move(to: start)
                line.addLine(to: center)
                context.stroke(line, with: .color(ink.opacity(0.75)), lineWidth: 3)
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }
            let length = simd_distance(patch, corner.wheelCenter) * corner.wheelForceN / maxForce
            guard let tip = lens.screenPoint(patch + SIMD3(0, 0, length), matrix: matrix, size: size) else { continue }
            let dx = tip.x - start.x, dy = tip.y - start.y
            let span = hypot(dx,dy)
            guard span >= 4 else { continue }
            let u = min(8, span * 0.6) / span
            var vector = Path()
            vector.move(to: start)
            vector.addLine(to: tip)
            for side: CGFloat in [-0.5, 0.5] {
                vector.move(to: tip)
                vector.addLine(to: CGPoint(x: tip.x - u * (dx + side * dy), y: tip.y - u * (dy - side * dx)))
            }
            context.stroke(vector, with: .color(ink), lineWidth: 5)
            context.stroke(vector, with: .color(color), lineWidth: 2.5)
        }
        if let c = center, CGRect(origin: .zero, size: size).contains(c) {
            let dot = Path(ellipseIn: CGRect(x: c.x-5, y: c.y-5, width: 10, height: 10))
            context.fill(dot, with: .color(ink))
            context.stroke(dot, with: .color(.white), lineWidth: 2)
        }
    }
}
