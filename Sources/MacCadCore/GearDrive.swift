import Foundation
import MacCadSketch

extension SpurGearParameters {
    /// A straight-sided axial rack wrapped around a cylinder. Each turn advances
    /// by starts × axial pitch, so the planar flanks are Archimedean spirals.
    func wormProfile(id: CADID, starts: Int) -> SketchDraft {
        let pitch = 2 * Double.pi / Double(starts)
        let half = pitchToothThickness / (module * Double(starts))
        let slope = tan(pressureAngleRadians) / Double(starts)
        let root = rootDiameter / 2, tip = tipDiameter / 2
        let low = half + 2.5 * slope, high = half - 2 * slope
        var edges: [SketchEntity] = []
        func add(_ curve: Curve, _ role: String, _ index: Int) {
            edges.append(SketchEntity(curve, id: .derived(from: "org.maccad.worm/\(id)/\(role)/\(index)")))
        }
        func arc(_ radius: Double, _ start: Double, _ sweep: Double, _ role: String) {
            let count = 1 + Int(sweep / (.pi / 2))
            let delta = sweep / Double(count)
            for i in 0..<count {
                add(.arc(center: .zero, radius: radius, startAngle: start + delta * Double(i), sweep: delta), role, i)
            }
        }
        func flank(_ a: Double, _ b: Double, _ r: Double, _ end: Double, _ role: String) {
            // Interpolate both positions and tangents. A 0.13 rad span keeps
            // radial error below 0.001 mm even at the maximum diameter.
            let count = Int(ceil((b - a) / 0.13))
            let da = (b - a) / Double(count), dr = (end - r) / Double(count)
            func knot(_ i: Int) -> (Point2, Point2) {
                let angle = a + Double(i) * da, radius = r + Double(i) * dr
                let radial = Point2(cos(angle), sin(angle))
                let tangent = Point2(-radial.y, radial.x)
                let handle = (dr / 3) * radial + (da * radius / 3) * tangent
                return (radius * radial, handle)
            }
            for i in 0..<count {
                let (p, u) = knot(i), (q, v) = knot(i + 1)
                add(.spline(start: p, control1: p + u, control2: q - v, end: q), role, i)
            }
        }
        for i in 0..<starts {
            let a = phase + pitch * Double(i)
            flank(a - low, a - high, root, tip, "\(i)/rise")
            arc(tip, a - high, 2 * high, "\(i)/crest")
            flank(a + high, a + low, tip, root, "\(i)/fall")
            arc(root, a + low, pitch - 2 * low, "\(i)/root")
        }
        if boreDiameter > 0 { add(.circle(center: .zero, radius: boreDiameter / 2), "bore", 0) }
        return SketchDraft(entities: edges)
    }
}
