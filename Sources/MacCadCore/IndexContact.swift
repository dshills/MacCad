import Foundation
import MacCadSketch
import simd

extension MotorDrive {
    /// External straight-slot Geneva. Persist identities, never a baked angle
    /// table. Resolve from the current placed B-rep edges after every edit.
    public struct IndexContact: Codable, Equatable, Sendable {
        public var roller: CADID
        public var wheel: CADID
        public var slots: Int
        public init(roller: CADID, wheel: CADID, slots: Int) {
            self.roller = roller
            self.wheel = wheel
            self.slots = slots
        }

        func resolve(bodies: [CADID: EvaluatedBody], crank: Resolved.Step, pivot: SIMD3<Double>,
                     axis: Axis, direction: Double) throws -> IndexGeometry {
            guard let pin = bodies[roller], let star = bodies[wheel], crank.stage.axis == axis else {
                throw SketchError.invalid("Place the roller and wheel on parallel crank and index axes.")
            }
            let n = axis.vector
            func planar(_ v: SIMD3<Double>) -> SIMD3<Double> { v - n * simd_dot(n, v) }
            let line = planar(crank.pivot - pivot)
            let distance = simd_length(line)
            guard distance > 0.001 else { throw SketchError.invalid("Separate the crank and wheel centers.") }
            let pinBox = pin.scene.properties, starBox = star.scene.properties
            let pinCenter = (pinBox.minimum + pinBox.maximum) / 2
            let rollerOffset = planar(pinCenter - crank.pivot)
            let throwMM = simd_length(rollerOffset)
            let overlap = simd_dot(n, simd_min(pinBox.maximum, starBox.maximum) - simd_max(pinBox.minimum, starBox.minimum))
            let halfPitch = Double.pi / Double(slots)
            let tolerance = max(1e-5, distance * 1e-6)
            guard overlap > tolerance,
                  simd_length(rollerOffset - line * sin(halfPitch)) < tolerance else {
                throw SketchError.invalid("Start the roller on the outward centerline with throw = center distance × sin(π/slots). The roller must overlap the slot depth.")
            }
            let roll = pin.scene.mesh
            let radii = roll.circularEdges.filter {
                abs(simd_dot($0.normal, n)) > 0.999999 &&
                simd_length(planar(roll.origin + $0.center - pinCenter)) < tolerance
            }.map(\.radius)
            guard let radius = radii.max(), radius > tolerance else {
                throw SketchError.invalid("Select a cylindrical roller concentric with its circular rims.")
            }
            let mesh = star.scene.mesh
            let roots = mesh.circularEdges.filter {
                abs(simd_dot($0.normal, n)) > 0.999999 &&
                abs(simd_length(planar(mesh.origin + $0.center - pivot)) - (distance - throwMM)) < tolerance
            }
            var widths = [Double]()
            let radial = line / distance
            let tangent = simd_cross(n, radial)
            let entry = sqrt(distance * distance - throwMM * throwMM)
            // Both straight flanks must meet the root and extend beyond the
            // tangent point. A pattern of round holes alone is not a slot.
            for i in 0..<slots {
                let angle = Double(2*i + 1) * halfPitch
                let u = cos(angle) * radial + sin(angle) * tangent
                let v = simd_cross(n, u)
                let root = (distance - throwMM) * u
                guard let arc = roots.first(where: {
                    simd_length(planar(mesh.origin + $0.center - pivot) - root) < tolerance
                }) else { throw SketchError.invalid("Each radial slot needs a round root at the roller's closest approach.") }
                for sign in [-1.0, 1.0] {
                    let foot = root + v * (sign * arc.radius)
                    let flank = mesh.edges.contains { edge in
                        guard edge.isStraight, let a = edge.points.first, let b = edge.points.last else { return false }
                        let p = planar(mesh.edgePoints[a] + mesh.origin - pivot)
                        let q = planar(mesh.edgePoints[b] + mesh.origin - pivot)
                        let delta = simd_length(p - foot) < tolerance ? q - foot : p - foot
                        return min(simd_length(p - foot), simd_length(q - foot)) < tolerance &&
                            abs(simd_dot(v, delta)) < tolerance && simd_dot(u, delta) + distance - throwMM >= entry - tolerance
                    }
                    guard flank else { throw SketchError.invalid("Extend both straight slot flanks from the root through the roller's entry radius.") }
                }
                widths.append(arc.radius * 2)
            }
            guard let width = widths.first, widths.allSatisfy({ abs($0 - width) < tolerance }) else {
                throw SketchError.invalid("Match the widths of every radial slot.")
            }
            return try IndexGeometry(slots: slots, centersMM: distance, rollerRadiusMM: radius, slotWidthMM: width,
                                     reverse: direction < 0)
        }
    }

    public struct IndexGeometry: Sendable, Equatable, Codable {
        public let slots: Int
        public let centersMM, rollerRadiusMM, slotWidthMM: Double
        public let reverse: Bool
        public var clearanceMM: Double { max(0, slotWidthMM * 0.5 - rollerRadiusMM) }
        public var halfPitch: Double { .pi / Double(slots) }
        public var throwMM: Double { centersMM * sin(halfPitch) }
        public var entry: Double { 0.25 + 0.5 / Double(slots) }
        public var exit: Double { 1 - entry }

        public init(slots: Int, centersMM: Double, rollerRadiusMM: Double, slotWidthMM: Double, reverse: Bool = false) throws {
            guard (3...32).contains(slots), (0.01...100000).contains(centersMM),
                  rollerRadiusMM > 0, slotWidthMM >= 2 * rollerRadiusMM - 1e-7,
                  slotWidthMM / 2 < centersMM * (1 - sin(.pi / Double(slots))) * sin(.pi / Double(slots)) else {
                throw SketchError.invalid("Use 3–32 distinct slots with enough width for the roller and room between adjacent roots.")
            }
            self.slots = slots
            self.centersMM = centersMM
            self.rollerRadiusMM = rollerRadiusMM
            self.slotWidthMM = slotWidthMM
            self.reverse = reverse
        }

        /// The pin takes up the side clearance, then its outside is tangent
        /// to the pushing flank. An ideal locating detent seats the residual
        /// play at exit. The two centers, rather than a time track, set lift.
        public func angle(at f: Double) -> Double {
            let sign = reverse ? 1.0 : -1.0
            if f <= entry { return 0 }
            if f >= exit { return sign * 2 * halfPitch }
            let theta = f * 2 * .pi
            let x = centersMM + throwMM * cos(theta), y = throwMM * sin(theta)
            let r = hypot(x,y), root = centersMM - throwMM
            let c = clearanceMM
            // Where the perpendicular projection falls behind the straight
            // flank, constrain the pin center to the round end of the slot.
            // Use the half-angle form to preserve small radial clearances.
            let play: Double
            if r * r - c * c < root * root {
                let chord2 = max(0, c * c - (r - root) * (r - root))
                play = 2 * asin(sqrt(chord2 / (4 * r * root)))
            } else {
                play = asin(c / r)
            }
            let travel = halfPitch - atan2(y, x)
            // During the last part of engagement the detent can take over
            // without crossing either flank. Stay inside the feasible cone.
            let release = max(0, min(1, (f - 0.5) / (exit - 0.5)))
            let seating = max(0, 1 - release * release)
            return sign * max(0, travel - play * seating)
        }
        public func phase(at f: Double) -> String {
            if f <= entry || f >= exit { return "dwell" }
            if angle(at: f) == 0 { return "takeUp" }
            return f <= 0.5 || clearanceMM == 0 ? "driving" : "seating"
        }
    }
}
