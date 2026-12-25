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

extension SpurGearParameters {
    var bevelSection: BevelSection? {
        guard let apexDistance else { return nil }
        return BevelSection(self, apex: apexDistance)
    }

    /// Generate each tooth in a plane normal to the pitch cone. A radial
    /// change of h in that section maps to R exp(h/C) on the end face.
    /// C is identical for both gears. Thus on the line of centers a crest
    /// advancing h into its mate meets the opposite flank at exactly −h,
    /// even when the pitch diameters differ.
    struct BevelSection {
        let pitch, apex, common, equivalent, base, pitchRoll, halfPitch, spiral: Double

        init(_ gear: SpurGearParameters, apex: Double) {
            self.apex = apex
            pitch = gear.pitchDiameter / 2
            let coneDistance = hypot(pitch, apex)
            common = pitch * apex / coneDistance
            equivalent = pitch * coneDistance / apex
            base = equivalent * cos(gear.pressureAngleRadians)
            pitchRoll = tan(gear.pressureAngleRadians)
            halfPitch = gear.pitchToothThickness / (2 * pitch)
            spiral = -tan(gear.helixAngle) * coneDistance / pitch
        }

        func radius(_ h: Double) -> Double { pitch * exp(h / common) }
        func roll(_ h: Double) -> Double {
            let r = equivalent + h
            return sqrt(max(0, (r - base) * (r + base))) / base
        }
        func halfAngle(_ h: Double) -> Double {
            let t = roll(h)
            return halfPitch + equivalent / pitch * (pitchRoll - atan(pitchRoll) - t + atan(t))
        }

        // The log spiral depends on distance from the common apex in 3D.
        // Factor it into this radial term and the kernel's axial twist.
        func phase(_ r: Double) -> Double { spiral * log(hypot(r, apex) / hypot(pitch, apex)) }

        func profile(id: CADID, gear: SpurGearParameters) throws -> SketchDraft {
            let low = -1.25 * gear.module, high = gear.module
            let root = radius(low), tip = radius(high)
            let step = 2 * Double.pi / Double(gear.teeth)
            let prefix = "org.maccad.bevel/\(id)/"
            var entities = [SketchEntity]()
            func add(_ curve: Curve, _ name: String) {
                entities.append(SketchEntity(curve, id: .derived(from: prefix + name)))
            }
            for tooth in 0..<gear.teeth {
                try Task.checkCancellation()
                let center = gear.phase + step * Double(tooth)
                func flank(_ sign: Double, _ name: String) {
                    // Hermite interpolation in involute roll angle. Continue
                    // below the virtual base circle in the section's radial direction.
                    func knot(_ h: Double, _ dh: Double) -> (Point2, Point2) {
                        let r = radius(h), angle = center + phase(r) + sign * halfAngle(h)
                        let radial = Point2(cos(angle), sin(angle))
                        let angular = Point2(-radial.y, radial.x)
                        let dPhase = spiral * r * r / (common * (r * r + apex * apex))
                        let dAngle = dPhase - sign * roll(h) * equivalent / (pitch * (equivalent + h))
                        let derivative = (r / common) * radial + (r * dAngle) * angular
                        return (r * radial, max(dh / 3, 0.0002) * derivative)
                    }
                    func span(_ a: (Point2, Point2), _ b: (Point2, Point2), _ index: String) {
                        let x = a.0 + a.1, y = b.0 - b.1
                        let curve: Curve = sign < 0
                            ? .spline(start: a.0, control1: x, control2: y, end: b.0)
                            : .spline(start: b.0, control1: y, control2: x, end: a.0)
                        add(curve, "\(tooth)/\(name)/\(index)")
                    }
                    let start = base - equivalent
                    let extendRoot = low < start - 0.001
                    if extendRoot {
                        let dh = start - low
                        span(knot(low, dh), knot(start, dh), "root")
                    }
                    func interval(_ a: Double, _ b: Double, _ region: String) {
                        let dt = (b - a) / 3
                        func point(_ i: Int) -> (Point2, Point2) {
                            let t = a + dt * Double(i), factor = hypot(1, t)
                            // Absorb sub-micron radial extensions in the first
                            // span. Its endpoint must still meet the root arc.
                            let height = t == 0 && !extendRoot ? low : base * factor - equivalent
                            return knot(height, base * t / factor * dt)
                        }
                        for j in 0..<3 { span(point(j), point(j + 1), "\(region)/\(j)") }
                    }
                    interval(roll(max(low, start)), pitchRoll, "inner")
                    interval(pitchRoll, roll(high), "outer")
                }
                flank(-1, "lower")
                add(.arc(center: .zero, radius: tip, startAngle: center + phase(tip) - halfAngle(high),
                         sweep: 2 * halfAngle(high)), "\(tooth)/tip")
                flank(1, "upper")
                add(.arc(center: .zero, radius: root, startAngle: center + phase(root) + halfAngle(low),
                         sweep: step - 2 * halfAngle(low)), "\(tooth)/root")
            }
            if gear.boreDiameter > 0 { add(.circle(center: .zero, radius: gear.boreDiameter / 2), "bore") }
            return SketchDraft(entities: entities)
        }
    }
}
