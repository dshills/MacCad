import Foundation
import simd

/// Translate a finite segment in the plane normal to it. Each solid
/// witness gives an upper bound on clearance for *every* nearby axis.
/// Use the most promising point of that bound for the next solid query.
struct PassageSearch {
    typealias Point = SIMD2<Double>
    typealias Vector = SIMD3<Double>

    private struct Site {
        let center: Point
        let axial: Double

        func squaredRadius(_ p: Point) -> Double {
            simd_distance_squared(center, p) + axial * axial
        }
    }

    let start, end: Vector
    let radius: Double
    private let direction, u, v: Vector
    private let length: Double
    private var sites = [Site]()

    init(start: Vector, end: Vector, radius: Double) {
        self.start = start
        self.end = end
        self.radius = radius
        length = simd_distance(start, end)
        direction = (end - start) / length
        let reference = abs(direction.x) < 0.8 ? Vector(1, 0, 0) : Vector(0, 1, 0)
        u = simd_normalize(simd_cross(direction, reference))
        v = simd_cross(direction, u)
    }

    mutating func observe(_ wall: Vector) {
        let d = wall - start
        let z = simd_dot(d, direction)
        let excess = max(0, -z, z - length)
        sites.append(Site(center: Point(simd_dot(d, u), simd_dot(d, v)), axial: excess))
    }

    /// A site's squared distance is convex. Its nearest-site region is a
    /// disk clipped by linear bisectors, even for witnesses past an end.
    /// Check the vertices of those regions and the farthest point of each
    /// circular arc. Evaluate against all witnesses to reject inactive sites.
    func next() -> (offset: Vector, upperRadius: Double) {
        precondition(!sites.isEmpty)
        var best = Point.zero
        var maximum = -1.0
        func consider(_ point: Point) {
            let magnitude = simd_length(point)
            guard magnitude <= radius + 1e-7 else { return }
            let p = magnitude > radius ? point * (radius / magnitude) : point
            var bound = Double.infinity
            for site in sites {
                bound = min(bound, site.squaredRadius(p))
                if bound <= maximum { return }
            }
            maximum = bound
            best = p
        }
        consider(.zero)
        consider(Point(radius, 0))
        for (i, a) in sites.enumerated() {
            let r = simd_length(a.center)
            if r > 0 { consider(a.center * (-radius / r)) }
            for j in 0..<i {
                let b = sites[j]
                let normal = b.center - a.center
                let separation = simd_length(normal)
                guard separation > 0 else { continue }
                let n = normal / separation
                let tangent = Point(-n.y, n.x)
                let delta = (b.axial - a.axial) * (b.axial + a.axial)
                let distance = (simd_dot(n, b.center + a.center) + delta / separation) / 2
                guard abs(distance) <= radius + 1e-7 else { continue }
                let origin = distance * n
                let edge = tangent * sqrt(max(0, radius * radius - distance * distance))
                consider(origin + edge)
                consider(origin - edge)
                for k in 0..<j {
                    let c = sites[k]
                    let side = c.center - a.center
                    let divisor = 2 * simd_dot(tangent, side)
                    guard divisor != 0 else { continue }
                    let axial = (c.axial - a.axial) * (c.axial + a.axial)
                    let along = (simd_dot(side, c.center + a.center - 2 * origin) + axial) / divisor
                    consider(origin + along * tangent)
                }
            }
        }
        return (best.x * u + best.y * v, sqrt(maximum))
    }
}

extension MaterialStack {
    struct Alignment {
        let initial: Passage
        let originalStart, originalEnd, offset: SIMD3<Double>
        let radius, upperDiameter: Double
        let probes: Int
        let converged: Bool

        @MainActor var object: MacCadMCP.Object {
            func xyz(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z] }
            return ["originalFromMM": xyz(originalStart), "originalToMM": xyz(originalEnd),
                    "initialPassage": initial.object, "searchRadiusMM": radius,
                    "offsetMM": xyz(offset), "distanceMM": simd_length(offset),
                    "probes": probes, "converged": converged, "diameterUpperBoundMM": upperDiameter]
        }
    }

    @MainActor
    func aligned(within radius: Double, measure: (SIMD3<Double>, SIMD3<Double>) async throws -> MaterialStack) async throws -> MaterialStack {
        guard let initial = passage else { throw MCPFailure("Provide diameterMM to find a parallel passage.") }
        var search = PassageSearch(start: start, end: end, radius: radius)
        var best = self
        var hit = initial, bestRadius = initial.radius
        for count in 1...24 {
            search.observe(hit.wall)
            let next = search.next()
            // Tighten the stopping criterion if contact is still undecided.
            let upper = 2 * max(bestRadius, next.upperRadius)
            let decided = bestRadius + 1e-7 >= initial.diameter / 2 || upper + 2e-7 < initial.diameter
            let converged = decided && upper - 2 * bestRadius <= 0.001
            if converged || count == 24 {
                best.alignment = .init(initial: initial, originalStart: start, originalEnd: end,
                                       offset: best.start - start, radius: radius, upperDiameter: upper,
                                       probes: count, converged: converged)
                return best
            }
            try Task.checkCancellation()
            let trial = try await measure(start + next.offset, end + next.offset)
            guard let result = trial.passage else { throw MCPFailure("Missing passage measurement.") }
            hit = result
            if result.radius > bestRadius {
                best = trial
                bestRadius = result.radius
            }
        }
        throw MCPFailure("Passage search did not finish.")
    }
}
