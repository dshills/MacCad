import Foundation
import simd

/// A serial arm. All pivots, axes and the tool point are specified in the same
/// assembly frame with every joint at zero. Distances are mm and angles degrees.
public struct RobotKinematics: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Kind: String, Codable, CaseIterable, Sendable { case revolute, prismatic }

    public struct Joint: Codable, Equatable, Sendable {
        public var name: String
        public var kind: Kind
        public var pivot, axis: Point
        public var lower, upper: Double
        /// Radius of the capsule from this moving pivot to the next one or to the tool.
        public var radius: Double

        public init(name: String, kind: Kind = .revolute, pivot: Point, axis: Point,
                    lower: Double, upper: Double, radius: Double = 0) {
            self.name = name; self.kind = kind; self.pivot = pivot; self.axis = axis
            self.lower = lower; self.upper = upper; self.radius = radius
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(name: c.decode(String.self, forKey: .name),
                          kind: c.decodeIfPresent(Kind.self, forKey: .kind) ?? .revolute,
                          pivot: c.decode(Point.self, forKey: .pivot), axis: c.decode(Point.self, forKey: .axis),
                          lower: c.decode(Double.self, forKey: .lower), upper: c.decode(Double.self, forKey: .upper),
                          radius: c.decodeIfPresent(Double.self, forKey: .radius) ?? 0)
        }

        fileprivate func limited(_ value: Double) -> Double { min(upper, max(lower, value)) }
    }

    /// Cumulative transform for bodies supplied at the authored zero pose.
    public struct Frame: Codable, Equatable, Sendable {
        public var translation: Point
        /// Unit quaternion in x, y, z, w order.
        public var rotation: SIMD4<Double>
        public init(translation: Point = .zero, rotation: SIMD4<Double> = [0, 0, 0, 1]) {
            self.translation = translation; self.rotation = rotation
        }
        public func point(_ p: Point) -> Point { simd_quatd(vector: rotation).act(p) + translation }
        public func inversePoint(_ p: Point) -> Point { simd_quatd(vector: rotation).inverse.act(p - translation) }
    }

    public struct Pose: Codable, Equatable, Sendable {
        public let values: [Double]
        public let tip: Point
        /// Fixed-axis XYZ Euler angles in degrees. Apply X first, then Y, then Z.
        public let orientation: Point
        public let pivots: [Point]
        public let frames: [Frame]
        public let singular: Bool
        public let atLimits: [String]
    }

    public struct Obstacle: Codable, Equatable, Sendable {
        public var name: String
        public var minimum, maximum: Point
        public init(name: String, minimum: Point, maximum: Point) {
            self.name = name; self.minimum = minimum; self.maximum = maximum
        }
    }

    public struct Clearance: Codable, Equatable, Sendable {
        public let distance: Double
        public let joint: Int
        public let obstacle: String
        public let onLink, onObstacle: Point
    }

    public struct Path: Codable, Equatable, Sendable {
        public let waypoints: [[Double]]
        public let poses: [Pose]
        /// Closest observed distance, not the bound used to certify the motion.
        public let minimumClearance: Double?
        public let closestObstacle: String?
        public let detour: Bool

        public func values(at progress: Double) throws -> [Double] {
            guard progress.isFinite, waypoints.count >= 2 else { throw ModelInputError("Choose a finite path position.") }
            let u = max(0, min(1, progress)) * Double(waypoints.count - 1)
            let i = min(Int(u), waypoints.count - 2)
            guard waypoints[i].count == waypoints[i+1].count else { throw ModelInputError("Match the joint counts at each waypoint.") }
            return RobotKinematics.mix(waypoints[i], waypoints[i+1], u - Double(i))
        }
    }

    public var joints: [Joint]
    public var toolTip: Point
    public init(joints: [Joint], toolTip: Point) {
        self.joints = joints; self.toolTip = toolTip
    }

    private static let rad = Double.pi / 180
    private static let primes = [2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37]
    private static func named(_ value: String) -> Bool {
        value.utf8.count <= 256 && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func validate() throws {
        guard (1...Self.primes.count).contains(joints.count), simd_length(toolTip) < 1e7,
              Set(joints.map(\.name)).count == joints.count else {
            throw ModelInputError("Choose 1–12 distinctly named joints and a finite tool point.")
        }
        for (i, joint) in joints.enumerated() {
            let limit = joint.kind == .revolute ? 3600.0 : 1e6
            guard Self.named(joint.name), simd_length(joint.pivot) < 1e7,
                  (1e-9...1e9).contains(simd_length(joint.axis)), (0...1e6).contains(joint.radius),
                  joint.lower >= -limit, joint.upper <= limit, joint.lower < joint.upper else {
                throw ModelInputError("Check joint \(i + 1). Set a name, pivot, nonzero axis, nonnegative link radius and increasing travel limits.")
            }
        }
    }

    private func check(_ values: [Double]) throws {
        guard values.count == joints.count else { throw ModelInputError("Supply one coordinate per robot joint.") }
        for (joint, value) in zip(joints, values) where !(joint.lower...joint.upper).contains(value) {
            throw ModelInputError("\(joint.name) must stay between \(joint.lower) and \(joint.upper).")
        }
    }

    private static func mix(_ a: [Double], _ b: [Double], _ t: Double) -> [Double] {
        if t <= 0 { return a }
        if t >= 1 { return b }
        return zip(a, b).map { x, y in max(min(x, y), min(max(x, y), x + t * (y - x))) }
    }

    private struct State {
        var pivots = [Point]()
        var axes = [Point]()
        var frames = [Frame]()
        var rotation = simd_quatd(real: 1, imag: .zero)
        var tip = Point.zero
    }

    private func state(_ values: [Double], frames: Bool = false) -> State {
        var result = State(), offset = Point.zero
        for (j, value) in zip(joints, values) {
            let axis = result.rotation.act(simd_normalize(j.axis))
            result.axes.append(axis)
            if j.kind == .prismatic { offset += axis * value }
            let pivot = result.rotation.act(j.pivot) + offset
            result.pivots.append(pivot)
            if j.kind == .revolute {
                result.rotation = simd_normalize(simd_quatd(angle: value * Self.rad, axis: axis) * result.rotation)
                offset = pivot - result.rotation.act(j.pivot)
            }
            if frames { result.frames.append(Frame(translation: offset, rotation: result.rotation.vector)) }
        }
        result.tip = result.rotation.act(toolTip) + offset
        return result
    }

    private static func angles(_ q: simd_quatd) -> Point {
        let m = simd_double3x3(q)
        let cy = hypot(m[0].x, m[0].y)
        let y = atan2(-m[0].z, cy)
        if cy < 1e-10 { return Point(0, y, atan2(-m[1].x, m[1].y)) / rad }
        return Point(atan2(m[1].z, m[2].z), y, atan2(m[0].y, m[0].x)) / rad
    }

    /// Normalize translational and rotational residuals to comparable magnitudes.
    private var scale: Double {
        var result = 1.0
        for i in joints.indices {
            let next = i+1 == joints.count ? toolTip : joints[i+1].pivot
            result = max(result, simd_distance(joints[i].pivot, next))
            if joints[i].kind == .prismatic { result = max(result, (joints[i].upper - joints[i].lower) * 0.25) }
        }
        return result
    }

    private struct Twist {
        var translation, rotation: Point
        func dot(_ v: Self) -> Double { simd_dot(translation, v.translation) + simd_dot(rotation, v.rotation) }
    }

    private func columns(_ s: State, scale: Double, oriented: Bool) -> [Twist] {
        joints.indices.map { i in
            let axis = s.axes[i]
            if joints[i].kind == .prismatic { return Twist(translation: axis, rotation: .zero) }
            let tangent = simd_cross(axis, s.tip - s.pivots[i]) / scale
            return Twist(translation: tangent, rotation: oriented ? axis : .zero)
        }
    }

    private func rank(_ s: State, oriented: Bool, scale: Double) -> Int {
        var basis = [Twist]()
        for var col in columns(s, scale: scale, oriented: oriented) {
            for b in basis {
                let d = b.dot(col)
                col.translation -= b.translation * d
                col.rotation -= b.rotation * d
            }
            let length = sqrt(col.dot(col))
            if length > 1e-6 {
                basis.append(Twist(translation: col.translation / length, rotation: col.rotation / length))
                if basis.count == (oriented ? 6 : 3) { break }
            }
        }
        return basis.count
    }

    /// Compare both translational and spatial mobility with attainable ranks.
    /// A planar arm never spans XYZ, and a wrist can turn without moving the
    /// tool point. Use deterministic interior poses to distinguish structural
    /// constraints from a local loss of mobility such as a straight elbow.
    private func singular(_ s: State) -> Bool {
        let size = scale
        let position = rank(s, oriented: false, scale: size)
        if position == joints.count { return false }
        let spatial = rank(s, oriented: true, scale: size)
        let checkPosition = position < min(3, joints.count)
        let checkSpatial = spatial < min(6, joints.count)
        guard checkPosition || checkSpatial else { return false }
        for index in [17, 47, 107] {
            let reference = state(sample(index))
            if checkPosition && rank(reference, oriented: false, scale: size) > position { return true }
            if checkSpatial && rank(reference, oriented: true, scale: size) > spatial { return true }
        }
        return false
    }

    private func pose(_ values: [Double]) -> Pose {
        let s = state(values, frames: true)
        let limits = joints.indices.filter { min(values[$0] - joints[$0].lower, joints[$0].upper - values[$0]) <= 1e-7 }
        return Pose(values: values, tip: s.tip, orientation: Self.angles(s.rotation), pivots: s.pivots, frames: s.frames,
                    singular: singular(s), atLimits: limits.map { joints[$0].name })
    }

    public func forward(_ values: [Double]) throws -> Pose {
        try validate()
        try check(values)
        return pose(values)
    }

    /// Fixed Halton sequence so repeated requests return the same workspace cloud.
    private func sample(_ index: Int) -> [Double] {
        joints.indices.map { i in
            var n = index, value = 0.0, place = 1.0
            let base = Self.primes[i]
            while n > 0 {
                place /= Double(base)
                value += Double(n % base) * place
                n /= base
            }
            let j = joints[i]
            return j.limited(j.lower + value * (j.upper - j.lower))
        }
    }

    public func reach(samples: Int = 512) throws -> [Point] {
        try validate()
        guard (1...4096).contains(samples) else { throw ModelInputError("Choose 1–4096 reach samples.") }
        return try (0..<samples).map { i in
            if i.isMultiple(of: 64) { try Task.checkCancellation() }
            let values = i == 0 ? joints.map { $0.limited(0) } : sample(i)
            return state(values).tip
        }
    }
}

extension RobotKinematics {
    /// Damped Gauss-Newton step. Freeze coordinates that push past an active
    /// stop and re-solve so a redundant joint can take over their contribution.
    private func step(_ jacobian: [Twist], _ residual: Twist, damping: Double, values: [Double]) -> [Double] {
        var active = Array(joints.indices)
        while !active.isEmpty {
            let n = active.count
            var l = [Double](repeating: 0, count: n*n)
            var rhs = active.map { jacobian[$0].dot(residual) }
            for i in 0..<n {
                for j in 0...i {
                    var x = jacobian[active[i]].dot(jacobian[active[j]])
                    for k in 0..<j { x -= l[i*n+k] * l[j*n+k] }
                    l[i*n+j] = i == j ? sqrt(max(0, x) + damping) : x / l[j*n+j]
                }
                for j in 0..<i { rhs[i] -= l[i*n+j] * rhs[j] }
                rhs[i] /= l[i*n+i]
            }
            var result = [Double](repeating: 0, count: joints.count)
            for i in (0..<n).reversed() {
                for j in (i+1)..<n { rhs[i] -= l[j*n+i] * rhs[j] }
                rhs[i] /= l[i*n+i]
                result[active[i]] = rhs[i]
            }
            active.removeAll { i in
                (values[i] == joints[i].lower && result[i] < 0) || (values[i] == joints[i].upper && result[i] > 0)
            }
            if active.count == n { return result }
        }
        return [Double](repeating: 0, count: joints.count)
    }

    /// Solve from the requested branch first. Retry deterministic seeds to escape
    /// dead centers, and never return a best-effort pose as a reached target.
    public func inverse(point: Point, orientation: Point? = nil, seed: [Double]) throws -> Pose {
        try validate()
        try check(seed)
        guard simd_length(point) < 1e7, simd_length(orientation ?? .zero) < 1e6 else {
            throw ModelInputError("Supply a finite tool position and optional XYZ angles in degrees.")
        }
        let target = orientation.map { a in
            let x = simd_quatd(angle: a.x * Self.rad, axis: [1, 0, 0])
            let y = simd_quatd(angle: a.y * Self.rad, axis: [0, 1, 0])
            let z = simd_quatd(angle: a.z * Self.rad, axis: [0, 0, 1])
            return z * y * x
        }
        let scale = self.scale
        func error(_ s: State) -> Twist {
            var rotation = Point.zero
            if let target {
                let q = target * s.rotation.inverse
                let length = simd_length(q.imag)
                if length > 1e-14 {
                    let angle = 2 * atan2(length, abs(q.real))
                    rotation = q.imag * ((q.real < 0 ? -angle : angle) / length)
                }
            }
            return Twist(translation: (point - s.tip) / scale, rotation: rotation)
        }
        var closest = Double.infinity
        for restart in 0...(target == nil ? 15 : 31) {
            var values = seed
            if restart > 0 {
                let broad = sample(restart)
                if restart <= 4 {
                    for (i, j) in joints.enumerated() {
                        let middle = (j.upper + j.lower) * 0.5
                        let delta = (broad[i] - middle) / (j.upper - j.lower)
                        let span = j.kind == .revolute ? 100.0 : scale
                        values[i] = j.limited(seed[i] + span * delta)
                    }
                } else { values = broad }
            }
            var s = state(values), damping = 1e-4
            for iteration in 0..<96 {
                if iteration.isMultiple(of: 16) { try Task.checkCancellation() }
                let e = error(s)
                let mm = simd_length(e.translation) * scale
                closest = min(closest, mm)
                if mm <= 1e-5 && simd_length(e.rotation) <= 1e-7 {
                    // Multi-turn axes should not rewind a full revolution when
                    // a neighboring representation of the solution is in range.
                    for i in joints.indices where joints[i].kind == .revolute {
                        let nearest = values[i] + 360 * ((seed[i] - values[i]) / 360).rounded(.toNearestOrEven)
                        if (joints[i].lower...joints[i].upper).contains(nearest) { values[i] = nearest }
                    }
                    return pose(values)
                }
                let j = columns(s, scale: scale, oriented: target != nil)
                let direction = step(j, e, damping: damping, values: values)
                let peak = direction.reduce(0.0) { max($0, abs($1)) }
                if peak < 1e-14 { break }
                var factor = min(1, 0.5 / peak)
                var improved = false
                for _ in 0..<7 {
                    let next = joints.indices.map { i -> Double in
                        let unit = joints[i].kind == .revolute ? 1 / Self.rad : scale
                        return joints[i].limited(values[i] + direction[i] * factor * unit)
                    }
                    let candidate = state(next)
                    let trial = error(candidate)
                    if trial.dot(trial) < e.dot(e) {
                        values = next; s = candidate
                        damping = max(1e-12, damping * 0.4)
                        improved = true
                        break
                    }
                    factor *= 0.5
                }
                if !improved {
                    damping *= 20
                    if damping > 1e3 { break }
                }
            }
        }
        let miss = String(format: "%.4g", closest)
        throw ModelInputError("No robot pose found within travel. Closest position miss \(miss) mm. Change the target, orientation or seed.")
    }
}

extension RobotKinematics {
    private func check(_ obstacles: [Obstacle]) throws {
        guard obstacles.count <= 128, obstacles.allSatisfy({ o in
            Self.named(o.name) && simd_length(o.minimum) < 1e7 && simd_length(o.maximum) < 1e7 &&
            simd_reduce_min(o.maximum - o.minimum) >= 0
        }) else {
            throw ModelInputError("Choose at most 128 named obstacle boxes with finite, ordered corners.")
        }
    }

    /// Outside the box the squared distance to each active set of faces is
    /// quadratic along the segment. Inside, signed distance is the maximum
    /// of six affine plane distances, minimized at an endpoint or a crossing.
    private func separation(_ a: Point, _ b: Point, joint: Int, box: Obstacle) -> Clearance {
        let v = b - a, lo = box.minimum, hi = box.maximum
        var cuts: [Double] = [0, 1]
        for k in 0..<3 where v[k] != 0 {
            for boundary in [lo[k], hi[k]] {
                let t = (boundary - a[k]) / v[k]
                if t > 0 && t < 1 { cuts.append(t) }
            }
        }
        cuts.sort()
        var distance = Double.infinity, center = a, normal = Point.zero
        func inspect(_ t: Double) {
            let p = a + v * t
            let d = p - simd_clamp(p, lo, hi)
            let length = simd_length(d)
            if length > 0 {
                if length < distance { distance = length; center = p; normal = d / length }
            } else {
                let sides = simd_max(lo - p, p - hi)
                let depth = simd_reduce_max(sides)
                if depth < distance {
                    let k = sides.x == depth ? 0 : (sides.y == depth ? 1 : 2)
                    normal = .zero
                    normal[k] = lo[k] - p[k] == depth ? -1 : 1
                    distance = depth; center = p
                }
            }
        }
        inspect(0); inspect(1)
        for (l, r) in zip(cuts, cuts.dropFirst()) where l < r {
            let middle = a + v * ((l + r) * 0.5)
            var slope = 0.0, curvature = 0.0, outside = false
            for k in 0..<3 where middle[k] < lo[k] || middle[k] > hi[k] {
                let boundary = middle[k] < lo[k] ? lo[k] : hi[k]
                slope += (a[k] - boundary) * v[k]
                curvature += v[k] * v[k]
                outside = true
            }
            if outside {
                inspect(curvature > 0 ? min(r, max(l, -slope / curvature)) : l)
            } else {
                let base = [lo.x-a.x, lo.y-a.y, lo.z-a.z, a.x-hi.x, a.y-hi.y, a.z-hi.z]
                let rate = [-v.x, -v.y, -v.z, v.x, v.y, v.z]
                for i in 0..<6 {
                    for j in 0..<i where rate[i] != rate[j] {
                        let t = (base[j] - base[i]) / (rate[i] - rate[j])
                        if l <= t && t <= r { inspect(t) }
                    }
                }
            }
        }
        let radius = joints[joint].radius
        return Clearance(distance: distance - radius, joint: joint, obstacle: box.name,
                         onLink: center - normal * radius, onObstacle: center - normal * distance)
    }

    private func nearest(_ s: State, _ obstacles: [Obstacle], links: Range<Int>? = nil) -> Clearance? {
        var nearest: Clearance?
        for i in links ?? joints.indices {
            let a = s.pivots[i], b = i+1 < joints.count ? s.pivots[i+1] : s.tip
            let low = simd_min(a, b), high = simd_max(a, b)
            for box in obstacles {
                if let nearest {
                    let separation = simd_reduce_max(simd_max(low - box.maximum, box.minimum - high))
                    if separation > max(0, nearest.distance + joints[i].radius) { continue }
                }
                let hit = separation(a, b, joint: i, box: box)
                if hit.distance < nearest?.distance ?? .infinity { nearest = hit }
            }
        }
        return nearest
    }

    public func clearance(_ values: [Double], obstacles: [Obstacle]) throws -> Clearance? {
        try validate()
        try check(values)
        try check(obstacles)
        return nearest(state(values), obstacles)
    }

    /// Closest obstacle for each link, in joint order. With no obstacles there
    /// are no witnesses, so the result is empty.
    public func clearances(_ values: [Double], obstacles: [Obstacle]) throws -> [Clearance] {
        try validate()
        try check(values)
        try check(obstacles)
        guard !obstacles.isEmpty else { return [] }
        let s = state(values)
        return joints.indices.compactMap { nearest(s, obstacles, links: $0..<($0+1)) }
    }

    /// Bound the motion of any point on a capsule over one full segment. Every
    /// upstream rotation sweeps each subsequent span, including slide extension.
    /// A linear interpolation of the endpoints also bounds the capsule centerline.
    private func motionBound(_ a: [Double], _ b: [Double]) -> Double {
        var angle = 0.0, distance = 0.0
        for i in joints.indices {
            let j = joints[i]
            let delta = abs(a[i] - b[i])
            if j.kind == .prismatic {
                distance += delta + angle * max(abs(a[i]), abs(b[i]))
            } else { angle += delta * Self.rad }
            let next = i+1 < joints.count ? joints[i+1].pivot : toolTip
            distance += angle * simd_distance(j.pivot, next)
        }
        return distance
    }

    /// Only accepts edges whose continuous joint-linear sweep can be separated
    /// from every box. A thin obstruction cannot hide between output samples.
    /// Searches single and paired via poses when the direct motion is blocked.
    public func plan(from: [Double], to: [Double], obstacles: [Obstacle], clearance: Double = 0,
                     samples: Int = 24) throws -> Path {
        try validate()
        try check(from)
        try check(to)
        try check(obstacles)
        guard (0...1e6).contains(clearance), (1...256).contains(samples) else {
            throw ModelInputError("Choose nonnegative clearance up to 1,000,000 mm and 1–256 samples per segment.")
        }
        let threshold = clearance + 1e-8
        var budget = min(32_768, 4_000_000 / max(1, obstacles.count * joints.count))
        var closest: Clearance?
        func inspect(_ values: [Double]) -> Clearance? {
            guard let hit = nearest(state(values), obstacles) else { return nil }
            if hit.distance < closest?.distance ?? .infinity { closest = hit }
            return hit
        }
        for (end, values) in [("Start", from), ("Goal", to)] {
            if let hit = inspect(values), hit.distance <= threshold {
                throw ModelInputError("\(end) clearance is insufficient between \(joints[hit.joint].name) and \(hit.obstacle).")
            }
        }
        var blocked: Clearance?
        func clear(_ a: [Double], _ b: [Double], _ halfTravel: Double, _ depth: Int) throws -> Bool {
            if obstacles.isEmpty { return true }
            guard budget > 0 else { return false }
            budget -= 1
            if budget.isMultiple(of: 32) { try Task.checkCancellation() }
            let mid = Self.mix(a, b, 0.5)
            guard let hit = inspect(mid) else { return true }
            if hit.distance > threshold + halfTravel { return true }
            if hit.distance <= threshold || depth == 0 {
                if blocked == nil { blocked = hit }
                return false
            }
            guard try clear(a, mid, halfTravel * 0.5, depth-1) else { return false }
            return try clear(mid, b, halfTravel * 0.5, depth-1)
        }
        let initial = closest
        func feasible(_ path: [[Double]]) throws -> Bool {
            closest = initial
            for values in path.dropFirst().dropLast() {
                if let hit = inspect(values), hit.distance <= threshold { return false }
            }
            for (a, b) in zip(path, path.dropFirst()) {
                if try !clear(a, b, motionBound(a, b) * 0.5, 20) { return false }
            }
            return true
        }
        var path = [from, to]
        if try !feasible(path) {
            let mid = Self.mix(from, to, 0.5)
            var options = [[[Double]]]()
            for i in joints.indices {
                let j = joints[i]
                for fraction in [0.125, 0.25, 0.5, 1.0] {
                    for end in [j.lower, j.upper] where end != mid[i] {
                        let value = j.limited(mid[i] + fraction * (end - mid[i]))
                        var via = mid, start = from, goal = to
                        via[i] = value; start[i] = value; goal[i] = value
                        options.append([from, via, to])
                        if start != goal && start != from && goal != to { options.append([from, start, goal, to]) }
                    }
                }
            }
            for k in 1...64 { options.append([from, sample(k), to]) }
            // Normalize by available travel. Stable tie-breaking preserves repeated plans.
            func cost(_ candidate: [[Double]]) -> Double {
                var length = 0.0
                for (a, b) in zip(candidate, candidate.dropFirst()) {
                    var squared = 0.0
                    for i in joints.indices {
                        let f = (b[i] - a[i]) / (joints[i].upper - joints[i].lower)
                        squared += f * f
                    }
                    length += sqrt(squared)
                }
                return length
            }
            let costs = options.map(cost)
            let ranked = options.indices.sorted { costs[$0] < costs[$1] }
            for index in ranked {
                try Task.checkCancellation()
                if budget <= 0 { break }
                if try feasible(options[index]) { path = options[index]; break }
            }
            if path.count == 2 {
                let whereBlocked = blocked.map { " near \($0.obstacle)" } ?? ""
                throw ModelInputError("No clear robot path verified\(whereBlocked). Add an intermediate pose or adjust the obstacle boxes.")
            }
        }
        var poses = [pose(from)]
        for (a, b) in zip(path, path.dropFirst()) {
            for k in 1...samples {
                if k.isMultiple(of: 16) { try Task.checkCancellation() }
                let values = Self.mix(a, b, Double(k) / Double(samples))
                poses.append(pose(values))
                if !obstacles.isEmpty { _ = inspect(values) }
            }
        }
        return Path(waypoints: path, poses: poses, minimumClearance: closest?.distance,
                    closestObstacle: closest?.obstacle, detour: path.count > 2)
    }
}
