import MacCadCore
import SwiftUI
import simd

/// MOD-172. A face-offset illustration of one build, never a deformation of the B-rep.
/// A positive size deviation always moves the second face away from the first, even
/// for dimensions subtracted from the chain or defined in reverse station order.
struct ProductionReplay: View {
    let part: PartEvaluation
    let spans: [StackAnalysis.Span]
    let deviationsMM: [Double]
    let exaggeration: Double

    private typealias Point = SIMD3<Double>
    private let mint = Color(red: 0.29, green: 0.95, blue: 0.80)
    private let amber = Color(red: 1, green: 0.66, blue: 0.31)
    private let ice = Color(red: 0.66, green: 0.82, blue: 0.97)

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let scale = min(size.width / 540, size.height / 230)
            context.scaleBy(x: scale, y: scale)
            draw(&context, size: CGSize(width: size.width / scale, height: size.height / scale))
        }.clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityLabel("Axial deviations at \(exaggeration) times scale")
    }

    private func draw(_ c: inout GraphicsContext, size: CGSize) {
        let w = size.width, h = size.height
        let gradient = Gradient(colors: [Color(red: 0.08, green: 0.17, blue: 0.25), Color(red: 0.025, green: 0.047, blue: 0.086)])
        c.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
        func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: Color, _ width: CGFloat) {
            let label = Text(verbatim: value).font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
            c.draw(label.foregroundColor(color), in: CGRect(x: x, y: y, width: width, height: size * 1.4))
        }
        guard let first = spans.first, deviationsMM.count == spans.count, exaggeration.isFinite, exaggeration >= 0,
              deviationsMM.allSatisfy({ ($0 * exaggeration).isFinite }) else { return }
        let axis = first.axis
        let side = simd_normalize(simd_cross(abs(axis.z) < 0.9 ? Point(0,0,1) : Point(0,1,0), axis))
        let right = simd_normalize(axis + side * 0.5)
        let down = simd_normalize(simd_cross(side, axis) - 0.12 * axis + 0.24 * side)
        let meshList = spans.compactMap { part.active[$0.term.body].flatMap(part.assembledBody)?.scene.mesh }
        guard meshList.count == spans.count else {
            text("Refresh the measured face pairs.", 16, 16, 14, amber, w - 32)
            return
        }
        let offsets = zip(spans, deviationsMM).map { span, deviation in
            simd_normalize(span.secondMM - span.firstMM) * deviation * exaggeration
        }
        let area = CGRect(x: 14, y: 34, width: w - 208, height: h - 66)
        func xy(_ p: Point) -> SIMD2<Double> { [simd_dot(p, right), simd_dot(p, down)] }
        var lo = SIMD2<Double>(repeating: .infinity), hi = -lo
        for i in spans.indices {
            let mesh = meshList[i]
            let offset = xy(offsets[i])
            for vertex in mesh.vertices {
                let p = xy(mesh.worldPoint(vertex.position))
                lo = simd_min(lo, simd_min(p, p + offset))
                hi = simd_max(hi, simd_max(p, p + offset))
            }
        }
        let scale = min(area.width / max(hi.x - lo.x, 1e-6), area.height / max(hi.y - lo.y, 1e-6)) * 0.94
        func project(_ point: Point) -> CGPoint {
            let p = (xy(point) - (lo + hi) * 0.5) * scale
            return CGPoint(x: area.midX + p.x, y: area.midY + p.y)
        }
        func tint(_ i: Int) -> Color { deviationsMM[i] == 0 ? ice : deviationsMM[i] > 0 ? mint : amber }
        c.drawLayer { layer in
            layer.clip(to: Path(area))
            let measured = Set(spans.map(\.term.body))
            var contextBudget = 32_000
            for body in part.visibleAssembledBodies where !measured.contains(body.id) {
                let mesh = body.scene.mesh
                let count = mesh.edgePoints.count + mesh.edgeDisplayIndices.count
                if count > contextBudget { continue }
                contextBudget -= count
                layer.stroke(wire(mesh, project), with: .color(ice.opacity(0.11)), lineWidth: 0.65)
            }
            var drawn = Set<UUID>()
            var contourBudget = 120_000
            for mesh in meshList where drawn.insert(mesh.id).inserted {
                layer.stroke(wire(mesh, project), with: .color(ice.opacity(0.42)), lineWidth: 0.95)
                // The two circular ends of a tube can look like unrelated washers.
                // Keep the longitudinal silhouettes without revealing the tessellation.
                if mesh.faceKeys.count <= contourBudget {
                    contourBudget -= mesh.faceKeys.count
                    contour(mesh, project, in: &layer)
                }
            }
            for i in spans.indices {
                let mesh = meshList[i], term = spans[i].term
                let datum = face(mesh, term.firstFace, project)
                let nominal = face(mesh, term.secondFace, project)
                let shift = xy(offsets[i]) * scale
                let actual = nominal.applying(.init(translationX: shift.x, y: shift.y))
                let color = tint(i)
                layer.fill(datum, with: .color(ice.opacity(0.13)))
                layer.fill(nominal, with: .color(.white.opacity(0.26)))
                layer.fill(actual, with: .color(color.opacity(0.70)))
            }
        }
        text("AXIAL REPLAY", 15, 10, 12, ice, 145)
        text(String(format: "Offsets ×%.4g", exaggeration), area.maxX - 104, 10, 11, ice, 120)
        text("Nominal", 15, h - 23, 11, ice, 83)
        text("− Shorter", 94, h - 23, 11, amber, 85)
        text("+ Longer", 179, h - 23, 11, mint, 85)
        let x = w - 174
        c.fill(Path(CGRect(x: x - 10, y: 12, width: 1, height: h - 24)), with: .color(ice.opacity(0.26)))
        text("LARGEST OFFSETS", x, 10, 12, ice, 163)
        let order = spans.indices.sorted { abs(deviationsMM[$0]) > abs(deviationsMM[$1]) }
        let maximum = max(1e-12, abs(deviationsMM[order[0]]))
        for (rank, i) in order.prefix(4).enumerated() {
            let y = 37 + CGFloat(rank) * 46
            text("\(i + 1)  " + spans[i].name, x, y, 11, .white, 163)
            text(String(format: "%+.5g µm", deviationsMM[i] * 1_000), x, y + 15, 12, tint(i), 163)
            let bar = CGRect(x: x, y: y + 34, width: 155 * abs(deviationsMM[i]) / maximum, height: 2)
            c.fill(Path(bar), with: .color(tint(i)))
        }
    }

    private func contour(_ mesh: DisplayMesh, _ project: (Point) -> CGPoint, in c: inout GraphicsContext) {
        let points = mesh.vertices.map { project(mesh.worldPoint($0.position)) }
        var edges = Set<SIMD2<UInt32>>()
        var shade = Path()
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.indices[i], b = mesh.indices[i+1], d = mesh.indices[i+2]
            let p = points[Int(a)], q = points[Int(b)], r = points[Int(d)]
            guard (q.x - p.x) * (r.y - p.y) < (q.y - p.y) * (r.x - p.x) else { continue }
            shade.move(to: p)
            shade.addLine(to: q)
            shade.addLine(to: r)
            shade.closeSubpath()
            for (x, y) in [(a,b), (b,d), (d,a)] {
                let edge = SIMD2(min(x,y), max(x,y))
                if !edges.insert(edge).inserted { edges.remove(edge) }
            }
        }
        c.fill(shade, with: .color(ice.opacity(0.07)))
        var outline = Path()
        for edge in edges {
            outline.move(to: points[Int(edge.x)])
            outline.addLine(to: points[Int(edge.y)])
        }
        c.stroke(outline, with: .color(ice.opacity(0.54)), lineWidth: 0.9)
    }

    private func wire(_ mesh: DisplayMesh, _ project: (Point) -> CGPoint) -> Path {
        var path = Path()
        for edge in mesh.edges where edge.role == .feature {
            var first = true
            mesh.forEachDisplaySegment(of: edge) { a, b in
                if first { path.move(to: project(mesh.worldPoint(a))); first = false }
                path.addLine(to: project(mesh.worldPoint(b)))
            }
        }
        return path
    }

    private func face(_ mesh: DisplayMesh, _ reference: String, _ project: (Point) -> CGPoint) -> Path {
        var path = Path()
        let id = mesh.preferredFaceReference(reference)
        guard let key = mesh.faceReferences.first(where: { $0.value == id })?.key else { return path }
        func point(_ i: Int) -> CGPoint { project(mesh.worldPoint(mesh.vertices[Int(mesh.indices[i])].position)) }
        for (triangle, ordinal) in mesh.faceKeys.enumerated() where ordinal == key {
            let i = 3 * triangle
            path.move(to: point(i))
            path.addLine(to: point(i + 1))
            path.addLine(to: point(i + 2))
            path.closeSubpath()
        }
        return path
    }
}
