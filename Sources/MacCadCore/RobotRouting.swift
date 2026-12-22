import Foundation
import simd

/// Route an assembly's cable or hose in millimeters. The first and last anchors
/// are the connectors. Interior anchors are through-clamps, in routing order.
public struct RobotRouting: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Kind: String, Codable, CaseIterable, Sendable { case cable, hose }

    public struct Obstacle: Codable, Equatable, Sendable {
        public var name: String
        public var minimum, maximum: Point
        public init(name: String, minimum: Point, maximum: Point) {
            self.name = name
            self.minimum = minimum
            self.maximum = maximum
        }
    }

    public var kind: Kind
    public var anchors: [Point]
    public var obstacles: [Obstacle]
    public var radiusMM, bendRadiusMM, clearanceMM, slackMM: Double
    /// An installed cut length. When absent, size to the route plus service slack.
    public var lengthMM: Double?

    public init(kind: Kind = .cable, anchors: [Point], obstacles: [Obstacle] = [],
                radiusMM: Double = 2, bendRadiusMM: Double = 12, clearanceMM: Double = 1,
                slackMM: Double = 0, lengthMM: Double? = nil) {
        self.kind = kind
        self.anchors = anchors
        self.obstacles = obstacles
        self.radiusMM = radiusMM
        self.bendRadiusMM = bendRadiusMM
        self.clearanceMM = clearanceMM
        self.slackMM = slackMM
        self.lengthMM = lengthMM
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(kind: c.decodeIfPresent(Kind.self, forKey: .kind) ?? .cable,
                      anchors: c.decode([Point].self, forKey: .anchors),
                      obstacles: c.decodeIfPresent([Obstacle].self, forKey: .obstacles) ?? [],
                      radiusMM: c.decodeIfPresent(Double.self, forKey: .radiusMM) ?? 2,
                      bendRadiusMM: c.decodeIfPresent(Double.self, forKey: .bendRadiusMM) ?? 12,
                      clearanceMM: c.decodeIfPresent(Double.self, forKey: .clearanceMM) ?? 1,
                      slackMM: c.decodeIfPresent(Double.self, forKey: .slackMM) ?? 0,
                      lengthMM: c.decodeIfPresent(Double.self, forKey: .lengthMM))
    }

    public struct Report: Codable, Equatable, Sendable {
        public let points: [Point]
        /// Exact length of the straight and circular pieces, with and without service loops.
        public let lengthMM, requiredMM: Double
        /// Conservative surface-to-box gap. Nil if no obstacles were supplied.
        public let minimumClearanceMM, minimumBendRadiusMM: Double?
        public let warnings: [String]
        public let feasible: Bool
    }

    public struct Sweep: Codable, Equatable, Sendable {
        public let reports: [Report]
        public let recommendedLengthMM: Double
        public let firstFailure: Int?
        public let feasible: Bool
    }

    public func solve() throws -> Report {
        let path = try layout(moving: false)
        return report(path, installed: lengthMM ?? (path.length + slackMM))
    }

    /// A joint can bring distinct supports together at an intermediate pose.
    /// Flag the unusable span at that time and let the next pose recover.
    public func solvePose() throws -> Report {
        let path = try layout(moving: true)
        return report(path, installed: lengthMM ?? (path.length + slackMM))
    }

    /// Independently solve each supplied pose using a single cut length.
    /// Intervening motion and self-contact are not evaluated.
    public static func sweep(_ poses: [Self]) throws -> Sweep {
        guard let first = poses.first, poses.count <= 256, poses.allSatisfy({
            $0.anchors.count == first.anchors.count && $0.kind == first.kind &&
            $0.radiusMM == first.radiusMM && $0.bendRadiusMM == first.bendRadiusMM &&
            $0.lengthMM == first.lengthMM
        }) else { throw ModelInputError("Provide 1–256 poses of the same line, clamp count and installed length.") }
        let paths = try poses.map { try $0.layout(moving: true) }
        let required = zip(poses, paths).map { $0.slackMM + $1.length }.max() ?? 0
        let reports = zip(poses, paths).map { $0.report($1, installed: first.lengthMM ?? required) }
        let failure = reports.firstIndex { !$0.feasible }
        return Sweep(reports: reports, recommendedLengthMM: required, firstFailure: failure, feasible: failure == nil)
    }
}

private extension RobotRouting.Obstacle {

    /// Slab clip. Omitting one coordinate gives the footprint of a candidate bypass.
    func interval(_ a: RobotRouting.Point, _ b: RobotRouting.Point, pad: Double, ignoring axis: Int? = nil) -> ClosedRange<Double>? {
        var lo = 0.0, hi = 1.0
        for k in 0..<3 where k != axis {
            let u = minimum[k] - pad - a[k], v = maximum[k] + pad - a[k], d = b[k] - a[k]
            if abs(d) < 1e-12 {
                if u > 0 || v < 0 { return nil }
            } else {
                lo = max(lo, min(u/d, v/d))
                hi = min(hi, max(u/d, v/d))
                if lo > hi { return nil }
            }
        }
        return lo...hi
    }

    /// Exact distance from a chord to the box. The squared point distance is
    /// quadratic between consecutive crossings of the six face planes.
    func distance(_ a: RobotRouting.Point, _ b: RobotRouting.Point) -> Double {
        let d = b - a
        var cuts = [0.0, 1.0]
        for k in 0..<3 where abs(d[k]) > 1e-12 {
            for value in [minimum[k], maximum[k]] {
                let t = (value - a[k]) / d[k]
                if t > 0 && t < 1 { cuts.append(t) }
            }
        }
        cuts.sort()
        var best = Double.infinity
        for (lo, hi) in zip(cuts, cuts.dropFirst()) where hi > lo {
            let mid = a + d * ((lo + hi) / 2)
            var m = 0.0, n = 0.0
            for k in 0..<3 where mid[k] < minimum[k] || mid[k] > maximum[k] {
                m += d[k] * d[k]
                n += d[k] * ((mid[k] < minimum[k] ? minimum[k] : maximum[k]) - a[k])
            }
            let t = m > 0 ? min(hi, max(lo, n / m)) : lo
            let p = a + d*t
            best = min(best, simd_distance_squared(p, simd_clamp(p, minimum, maximum)))
        }
        return sqrt(best)
    }
}

private extension RobotRouting {
    static let tolerance = 1e-6
    static let axes: [Point] = [[0,0,1], [0,1,0], [1,0,0]]
    struct Node {
        var point: Point
        var clamp: Bool
    }

    /// Search around the six faces of the directly obstructing boxes, shortest
    /// bypass first. Group overlapping blocks so a seam cannot become a waypoint.
    func route(_ a: Point, _ b: Point, budget: inout Int, depth: Int = 0) -> [Point]? {
        let gap = radiusMM + clearanceMM
        let blockers = obstacles.filter {
            $0.interval(a, b, pad: gap) != nil && $0.distance(a, b) < gap - Self.tolerance
        }
        guard var box = blockers.first else { return [] }
        guard depth < 6, budget > 0 else { return nil }
        budget -= 1
        for item in blockers.dropFirst() {
            box.minimum = simd_min(box.minimum, item.minimum)
            box.maximum = simd_max(box.maximum, item.maximum)
        }
        var paths: [(length: Double, points: [Point])] = []
        for axis in [2, 1, 0] {
            let pad = gap + bendRadiusMM
            guard let range = box.interval(a, b, pad: pad, ignoring: axis) else { continue }
            for level in [box.maximum[axis] + pad, box.minimum[axis] - pad] {
                var first = a + (b-a)*range.lowerBound, last = a + (b-a)*range.upperBound
                first[axis] = level
                last[axis] = level
                let points = [a, first, last, b]
                let lengths = zip(points, points.dropFirst()).map { simd_distance($0, $1) }
                guard lengths.allSatisfy({ $0 > Self.tolerance }),
                      box.distance(a, first) >= gap, box.distance(last, b) >= gap else { continue }
                paths.append((lengths.reduce(0,+), points))
            }
        }
        for path in paths.sorted(by: { $0.length < $1.length }) {
            var result = [Point]()
            for (start, end) in zip(path.points, path.points.dropFirst()) {
                guard let waypoints = route(start, end, budget: &budget, depth: depth+1) else { break }
                result += waypoints
                if end == b { return result }
                result.append(end)
            }
        }
        return nil
    }

    /// One circular arc, defined by its start, unit tangent and inward normal.
    struct Arc {
        let start, tangent, normal: Point
        let radius, angle: Double
        func point(_ t: Double) -> Point {
            start + tangent*(radius*sin(t)) + normal*(radius*(1-cos(t)))
        }
    }
    enum Piece {
        case line(Point, Point)
        case arc(Arc)
        var length: Double {
            switch self {
            case .line(let a, let b): return simd_distance(a, b)
            case .arc(let arc): return arc.radius * arc.angle
            }
        }
    }
    struct Path {
        var pieces: [Piece] = []
        var warnings: [String] = []
        var length: Double { pieces.reduce(0) { $0 + $1.length } }
    }

    func layout(moving: Bool) throws -> Path {
        guard (2...32).contains(anchors.count), anchors.allSatisfy({ simd_length($0) <= 1e6 }),
              (0.001...1e4).contains(radiusMM), bendRadiusMM > radiusMM, bendRadiusMM <= 1e5,
              (0...1e5).contains(clearanceMM), (0...1e6).contains(slackMM),
              lengthMM.map({ $0 > 0 && $0 <= 1e8 }) ?? true else {
            throw ModelInputError("Use 2–32 distinct consecutive anchors, a positive line radius, a larger bend radius and nonnegative gap and slack in mm.")
        }
        guard obstacles.count <= 64, obstacles.allSatisfy({ box in
            !box.name.isEmpty && box.name.count <= 100 && simd_length(box.minimum) <= 1e6 &&
            simd_length(box.maximum) <= 1e6 && simd_min(box.minimum, box.maximum) == box.minimum
        }) else { throw ModelInputError("Use up to 64 named obstacles with ordered, finite box coordinates.") }
        var nodes = [Node(point: anchors[0], clamp: true)]
        var path = Path(), budget = 32
        var a = anchors[0]
        for i in 1..<anchors.count {
            let b = anchors[i]
            if simd_distance(a,b) <= Self.tolerance {
                guard moving else { throw ModelInputError("Separate anchors \(i) and \(i+1) before saving the route.") }
                path.warnings.append("Anchors \(i) and \(i+1) coincide at this pose. Separate the supports.")
                continue
            }
            if let detours = route(a, b, budget: &budget) {
                nodes += detours.map { Node(point: $0, clamp: false) }
            } else {
                path.warnings.append("No clear bypass found between anchors \(i) and \(i+1). Move a support or obstacle.")
            }
            nodes.append(Node(point: b, clamp: true))
            a = b
        }
        if nodes.count == 1 {
            path.pieces = [.line(anchors[0],anchors[0])]
            return path
        }
        // A rounded corner normally misses its construction vertex. Move the
        // virtual vertices until every through-clamp lies on its arc midpoint.
        var vertices = nodes.map(\.point)
        var bends = [Int: Arc]()
        var solved = false
        for _ in 0..<32 {
            var proposed = vertices, largest = 0.0
            bends.removeAll(keepingCapacity: true)
            for k in 1..<(nodes.count-1) {
                let p = vertices[k], u = p - vertices[k-1], v = vertices[k+1] - p
                let a = simd_normalize(u), b = simd_normalize(v)
                let cosine = simd_dot(a,b)
                if cosine > 1 - 1e-14 { continue }
                guard cosine > -1 + 1e-10 else { largest = .infinity; break }
                let theta = acos(min(1,cosine))
                let offset = bendRadiusMM*tan(theta/2)
                let arc = Arc(start: p - a*offset, tangent: a, normal: simd_normalize(b - a*cosine),
                              radius: bendRadiusMM, angle: theta)
                bends[k] = arc
                if nodes[k].clamp {
                    let correction = nodes[k].point - arc.point(theta/2)
                    largest = max(largest, simd_length(correction))
                    proposed[k] += correction
                }
            }
            if largest < Self.tolerance { solved = true; break }
            if !largest.isFinite || largest > 1e6 { break }
            vertices = proposed
        }
        var start = vertices[0]
        for k in 1..<vertices.count {
            let arc = bends[k], end = arc?.start ?? vertices[k]
            if simd_dot(end-start, vertices[k]-vertices[k-1]) < -Self.tolerance { solved = false; break }
            if simd_distance(start, end) > Self.tolerance { path.pieces.append(.line(start, end)) }
            if let arc {
                path.pieces.append(.arc(arc))
                start = arc.point(arc.angle)
            } else {
                start = end
            }
        }
        if !solved {
            path.warnings.append("Bend radius does not fit. Increase the distance between supports or reduce the requested bend radius.")
            path.pieces = zip(nodes,nodes.dropFirst()).map { .line($0.point,$1.point) }
        }
        return path
    }
}

private extension RobotRouting {
    struct Drawing {
        var points: [Point] = []
        var clearance = Double.infinity, radius = Double.infinity
        var nearest: String?

        mutating func append(_ p: Point, route: RobotRouting, sagitta: Double = 0) {
            if let previous = points.last {
                for obstacle in route.obstacles {
                    // The arc stays within one sagitta of the displayed chord.
                    let gap = max(0, obstacle.distance(previous, p) - sagitta) - route.radiusMM
                    if gap < clearance {
                        nearest = obstacle.name
                        clearance = gap
                    }
                }
            }
            points.append(p)
        }

        mutating func draw(_ piece: Piece, route: RobotRouting) {
            switch piece {
            case .line(let a, let b):
                if points.isEmpty { points.append(a) }
                append(b, route: route)
            case .arc(let arc):
                if points.isEmpty { points.append(arc.start) }
                radius = min(radius, arc.radius)
                // Even divisions include the exact clamp at the midpoint.
                let count = 2 * max(1, Int(ceil(arc.angle * 12 / .pi)))
                let step = arc.angle / Double(count)
                let sagitta = arc.radius * (1 - cos(step/2))
                for i in 1...count {
                    append(arc.point(step * Double(i)), route: route, sagitta: sagitta)
                }
            }
        }
    }

    /// Four tangent arcs form a service loop. At 90° the two parallel legs
    /// extend instead, keeping both the cut length and minimum radius exact.
    func loop(_ a: Point, _ b: Point, extra: Double) -> [Piece]? {
        let span = simd_distance(a, b), tangent = simd_normalize(b-a)
        let limit = asin(min(1, span / (4*bendRadiusMM)))
        let full = span * (.pi/2 - 1)
        if span < 4*bendRadiusMM && extra > span * (limit/sin(limit) - 1) { return nil }
        var low = 0.0, high = limit
        if extra < full {
            for _ in 0..<40 {
                let theta = (low+high)/2
                if span * (theta/sin(theta) - 1) < extra { low = theta } else { high = theta }
            }
        }
        let theta = high, radius = span / (4*sin(theta)), leg = max(0, (extra-full)/2)
        for axis in Self.axes {
            let side = axis - tangent*simd_dot(tangent,axis)
            if simd_length(side) < 1e-5 { continue }
            for normal in [simd_normalize(side), -simd_normalize(side)] {
                var pieces = [Piece](), p = a
                for i in 0..<4 {
                    let angle = [0, theta, 0, -theta][i]
                    let direction = tangent*cos(angle) + normal*sin(angle)
                    let left = normal*cos(angle) - tangent*sin(angle)
                    if leg > 0 && (i == 1 || i == 3) {
                        let end = p + direction*leg
                        pieces.append(.line(p, end))
                        p = end
                    }
                    let arc = Arc(start: p, tangent: direction, normal: (i == 0 || i == 3) ? left : -left,
                                  radius: radius, angle: theta)
                    pieces.append(.arc(arc))
                    p = arc.point(theta)
                }
                if !obstacles.isEmpty {
                    var check = Drawing()
                    for piece in pieces { check.draw(piece, route: self) }
                    if check.clearance < clearanceMM - Self.tolerance { continue }
                }
                return pieces
            }
        }
        return nil
    }

    func report(_ path: Path, installed: Double) -> Report {
        let required = path.length, extra = installed - required
        var pieces = path.pieces, warnings = path.warnings
        if extra < -Self.tolerance {
            warnings.append("Installed \(kind.rawValue) is too short by \(String(format: "%.3f", -extra)) mm before service slack.")
        } else if extra < slackMM - Self.tolerance {
            warnings.append("The installed length does not provide the requested service slack.")
        }
        if extra > Self.tolerance && path.warnings.isEmpty {
            let spans = pieces.indices.filter { if case .line = pieces[$0] { return true }; return false }
                .sorted { pieces[$0].length > pieces[$1].length }
            var fitted = false
            for i in spans {
                guard case .line(let a, let b) = pieces[i], let service = loop(a, b, extra: extra) else { continue }
                pieces.replaceSubrange(i...i, with: service)
                fitted = true
                break
            }
            if !fitted { warnings.append("No clear span can take this service loop. Increase free span or reduce slack.") }
        }
        var drawing = Drawing()
        for piece in pieces { drawing.draw(piece, route: self) }
        if let name = drawing.nearest, drawing.clearance < clearanceMM - Self.tolerance {
            warnings.append("Insufficient clearance at \(name). Move the line or the obstacle.")
        }
        return Report(points: drawing.points, lengthMM: pieces.reduce(0) { $0 + $1.length },
                      requiredMM: required, minimumClearanceMM: drawing.clearance.isFinite ? drawing.clearance : nil,
                      minimumBendRadiusMM: !path.warnings.isEmpty ? 0 : (drawing.radius.isFinite ? drawing.radius : nil),
                      warnings: warnings, feasible: warnings.isEmpty)
    }
}
