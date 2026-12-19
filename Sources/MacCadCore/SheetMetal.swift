import Foundation
import MacCadSketch

/// A strip or a rectangular base with independently selected edge flanges. Straight runs are measured between tangent points.
/// Positive bends turn from +X toward +Z. Width lies along +Y.
public struct SheetMetalParameters: Equatable, Codable, Sendable {
    public static let maxBends = 16
    public static let maxPunches = 64

    /// The seed and its ring center share the same dimension references.
    /// Pattern pitches and angles always use the developed sheet axes.
    public struct Punch: Identifiable, Equatable, Codable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case round, slotAlong, slotAcross, keyhole, window, hexagon, notch, vNotch, endNotch, endVNotch, cornerClip

            public var isEndNotch: Bool { self == .endNotch || self == .endVNotch || self == .cornerClip }
            public var isVNotch: Bool { self == .vNotch || self == .endVNotch }
            public var isNotch: Bool { self == .notch || self == .vNotch || isEndNotch }
            public var usesDiamond: Bool { isVNotch || self == .cornerClip }
            fileprivate var polygonalCore: Bool { self == .hexagon || usesDiamond }
        }
        /// Counts include the seed. Columns follow the run and rows follow sheet width.
        public struct Grid: Equatable, Codable, Sendable {
            public let columns, rows: Int
            /// Signed steps from the seed. Negative values run toward the incoming tangent or Y = 0.
            public let alongPitch, acrossPitch: Double?

            /// Signed shift along the run for rows 2, 4, 6, … (one-based). Never accumulates.
            public let rowOffset: Double?
            /// Rotation of the grid axes about the first center. Punch orientation is independent.
            public let angleDegrees: Double?
            public var angle: Double { angleDegrees ?? 0 }

            public init(columns: Int, rows: Int, alongPitch: Double? = nil, acrossPitch: Double? = nil,
                        rowOffset: Double? = nil, angleDegrees: Double = 0) {
                self.angleDegrees = angleDegrees == 0 ? nil : angleDegrees
                self.rowOffset = rowOffset; self.columns = columns; self.rows = rows
                self.alongPitch = alongPitch; self.acrossPitch = acrossPitch
            }

            private static let allowedKeys: Set<String> = ["columns", "rows", "alongPitch", "acrossPitch", "rowOffset", "angleDegrees"]
            public init(from decoder: Decoder) throws {
                let c = try decoder.wireContainer(requiring: Self.allowedKeys)
                try self.init(columns: c.get("columns"), rows: c.get("rows"),
                              alongPitch: c.getPresent("alongPitch"), acrossPitch: c.getPresent("acrossPitch"),
                              rowOffset: c.getPresent("rowOffset"), angleDegrees: c.get("angleDegrees", default: 0))
            }
        }

        /// A signed arc around a point on the same flat run. The authored
        /// punch sets the radius and starting angle. Copies stay parallel by default.
        public struct Ring: Equatable, Codable, Sendable {
            public let count: Int
            public let centerAlong, centerAcross: Double

            /// Older full rings omit the sweep. Partial arcs include both endpoints.
            public let sweepDegrees: Double?
            public var sweep: Double { sweepDegrees ?? 360 }
            public let rotateCopies: Bool?

            public init(count: Int, centerAlong: Double, centerAcross: Double, sweepDegrees: Double = 360,
                        rotateCopies: Bool = false) {
                self.rotateCopies = rotateCopies ? true : nil
                // Snap roundoff from parameter expressions at a complete turn.
                let degrees = abs(abs(sweepDegrees) - 360) <= 1e-10 ? copysign(360, sweepDegrees) : sweepDegrees
                self.sweepDegrees = degrees == 360 ? nil : degrees
                self.count = count; self.centerAlong = centerAlong; self.centerAcross = centerAcross
            }

            private static let allowedKeys: Set<String> = ["count", "centerAlong", "centerAcross", "sweepDegrees", "rotateCopies"]
            public init(from decoder: Decoder) throws {
                let c = try decoder.wireContainer(requiring: Self.allowedKeys)
                try self.init(count: c.get("count"), centerAlong: c.get("centerAlong"), centerAcross: c.get("centerAcross"),
                              sweepDegrees: c.get("sweepDegrees", default: 360), rotateCopies: c.get("rotateCopies", default: false))
            }
        }

        public enum AlongReference: String, Codable, CaseIterable, Sendable { case start, end, outsideStart, outsideEnd }
        public enum AcrossReference: String, Codable, CaseIterable, Sendable { case near, far }
        private let alongFrom: AlongReference?; private let acrossFrom: AcrossReference?
        public var alongReference: AlongReference { alongFrom ?? .start }
        public var acrossReference: AcrossReference { acrossFrom ?? .near }

        public let ring: Ring?; public let grid: Grid?; public let id: CADID; public let run: Int
        public let along, across, diameter: Double
        private let shape: Kind?; public var kind: Kind { shape ?? .round }
        /// A keyhole starts at the head center and extends this far to the
        /// cap center along the rotated +X axis. Its diameter sizes the head.
        public let centerDistance: Double?
        /// Outside dimensions before rotation. A notch uses length along the
        /// run and width for its depth into the sheet from the selected edge.
        /// A keyhole uses only width, for the narrower neck.
        public let windowLength, windowWidth: Double?
        /// One-based pattern positions. Grids run along each row first.
        /// Keeping the seed reserves its ID even when all copies are omitted.
        private let skip: [Int]?; public var skippedPositions: [Int] { skip ?? [] }
        private let rotationDegrees: Double?; public var degrees: Double { rotationDegrees ?? 0 }
        public var rotation: Double { kind.isEndNotch ? .pi / 2 : degrees * (.pi / 180) }

        public init(id: CADID = CADID(), run: Int, along: Double, across: Double, diameter: Double,
                    kind: Kind = .round, centerDistance: Double? = nil,
                    windowLength: Double? = nil, windowWidth: Double? = nil, grid: Grid? = nil, ring: Ring? = nil,
                    rotationDegrees: Double = 0, skippedPositions: [Int] = [],
                    alongFrom: AlongReference = .start, acrossFrom: AcrossReference = .near) {
            self.alongFrom = alongFrom == .start ? nil : alongFrom
            self.acrossFrom = acrossFrom == .near ? nil : acrossFrom
            self.skip = skippedPositions.isEmpty ? nil : skippedPositions.sorted()
            self.rotationDegrees = rotationDegrees == 0 ? nil : rotationDegrees
            self.ring = ring; self.grid = grid; self.id = id; self.run = run
            self.along = along; self.across = across; self.diameter = diameter
            self.shape = kind == .round ? nil : kind
            self.centerDistance = centerDistance; self.windowLength = windowLength; self.windowWidth = windowWidth
        }

        private static let allowedKeys: Set<String> = [
            "id", "run", "along", "across", "diameter", "shape", "centerDistance", "windowLength",
            "windowWidth", "grid", "ring", "rotationDegrees", "skip", "alongFrom", "acrossFrom"
        ]
        public init(from decoder: Decoder) throws {
            let c = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(id: c.get("id"), run: c.get("run"), along: c.get("along"), across: c.get("across"),
                          diameter: c.get("diameter"), kind: c.get("shape", default: .round),
                          centerDistance: c.getPresent("centerDistance"), windowLength: c.getPresent("windowLength"),
                          windowWidth: c.getPresent("windowWidth"), grid: c.getPresent("grid"), ring: c.getPresent("ring"),
                          rotationDegrees: c.get("rotationDegrees", default: 0), skippedPositions: c.get("skip", default: []),
                          alongFrom: c.get("alongFrom", default: .start), acrossFrom: c.get("acrossFrom", default: .near))
        }

        /// Convert to physical tangent coordinates before making pattern
        /// copies, checking web clearance or exporting the blank.
        fileprivate func resolved(length: Double, width: Double, before: Double, after: Double) -> Punch {
            guard alongFrom != nil || acrossFrom != nil else { return self }
            func x(_ value: Double) -> Double {
                switch alongReference {
                case .start: value
                case .end: length - value
                case .outsideStart: value - before
                case .outsideEnd: length + after - value
                }
            }
            func y(_ value: Double) -> Double { acrossReference == .near ? value : width - value }
            let center = ring.map { Ring(count: $0.count, centerAlong: x($0.centerAlong), centerAcross: y($0.centerAcross),
                                         sweepDegrees: $0.sweep, rotateCopies: $0.rotateCopies == true) }
            return Punch(id: id, run: run, along: x(along), across: y(across), diameter: diameter, kind: kind,
                         centerDistance: centerDistance, windowLength: windowLength, windowWidth: windowWidth,
                         grid: grid, ring: center, rotationDegrees: degrees, skippedPositions: skippedPositions)
        }

        fileprivate func copy(id: CADID, along: Double, across: Double, turn: Double = 0) -> Punch {
            Punch(id: id, run: run, along: along, across: across, diameter: diameter, kind: kind,
                  centerDistance: centerDistance, windowLength: windowLength, windowWidth: windowWidth,
                  rotationDegrees: degrees + turn)
        }

        public var cornerRadius: Double { kind == .hexagon ? 0 : diameter / 2 }

        /// Hexagon diameter is the distance across opposite flats. Turn zero places a vertex along the run.
        public var hexagonOffsets: [Point2] {
            guard kind == .hexagon else { return [] }
            let r = diameter / sqrt(3.0), h = diameter / 2
            return [Point2(r, 0), Point2(r / 2, h), Point2(-r / 2, h),
                    Point2(-r, 0), Point2(-r / 2, -h), Point2(r / 2, -h)].map { Self.rotate($0, by: rotation) }
        }

        /// Half-extents of the core before rounding or rotation. A keyhole's
        /// bounding box is offset from its head by halfSpan.x along its axis.
        public var halfSpan: Point2 {
            switch kind {
            case .round: .zero
            case .hexagon: Point2(diameter / sqrt(3.0), diameter / 2)
            case .slotAlong: Point2((centerDistance ?? 0) / 2, 0)
            case .slotAcross: Point2(0, (centerDistance ?? 0) / 2)
            case .keyhole: Point2(((centerDistance ?? 0) + neckRadius - cornerRadius) / 2, 0)
            // At a corner only one quadrant of the diamond cuts the sheet.
            case .cornerClip: Point2(windowLength ?? 0, windowWidth ?? 0)
            // The notch tool straddles an edge. Only the inside half cuts stock.
            case .notch, .vNotch, .endNotch, .endVNotch: Point2(((windowLength ?? 0) - diameter) / 2, (windowWidth ?? 0) - cornerRadius)
            case .window: Point2(((windowLength ?? diameter) - diameter) / 2, ((windowWidth ?? diameter) - diameter) / 2)
            }
        }

        private static func rotate(_ p: Point2, by angle: Double) -> Point2 {
            let c = cos(angle), s = sin(angle)
            return Point2(p.x * c - p.y * s, p.x * s + p.y * c)
        }

        private func projectedSpan(at angle: Double) -> Point2 {
            let c = abs(cos(angle)), s = abs(sin(angle)), span = halfSpan
            return Point2(span.x * c + span.y * s, span.x * s + span.y * c)
        }

        public var axisSpan: Point2 {
            if kind.isEndNotch { return Point2(halfSpan.y, halfSpan.x) }
            if kind == .keyhole {
                let cap = capOffset
                return Point2(max(0, abs(cap.x) + neckRadius - cornerRadius),
                              max(0, abs(cap.y) + neckRadius - cornerRadius))
            }
            guard kind == .hexagon else { return projectedSpan(at: rotation) }
            return hexagonOffsets.reduce(.zero) { Point2(max($0.x, abs($1.x)), max($0.y, abs($1.y))) }
        }

        private var neckRadius: Double { (windowWidth ?? 0) / 2 }
        private var capOffset: Point2 { Self.rotate(Point2(centerDistance ?? 0, 0), by: rotation) }

        /// True if the resolved tool fits its run, including the required web
        /// at each edge or bend tangent. A keyhole is asymmetric about its head.
        public func fits(runLength: Double, sheetWidth: Double) -> Bool {
            let margin = cornerRadius + 0.01
            if kind == .keyhole {
                let cap = Point2(along, across) + capOffset
                let tip = neckRadius + 0.01
                return along >= margin && along <= runLength - margin &&
                    across >= margin && across <= sheetWidth - margin &&
                    cap.x >= tip && cap.x <= runLength - tip && cap.y >= tip && cap.y <= sheetWidth - tip
            }
            let span = axisSpan
            let x = margin + span.x, y = margin + span.y
            let reachesSide = kind == .cornerClip || (kind.isNotch && !kind.isEndNotch)
            let inRun = kind.isEndNotch ? (along == 0 || along == runLength)
                                        : (along >= x && along <= runLength - x)
            let inWidth = reachesSide ? (across == 0 || across == sheetWidth)
                                      : (across >= y && across <= sheetWidth - y)
            return inRun && inWidth
        }

        /// Distance to the polygon, segment or point before rounding.
        public func coreDistance(fromOffset p: Point2) -> Double {
            let q = Self.rotate(p, by: -rotation), span = halfSpan
            if kind == .keyhole {
                // Keep the same hit-test threshold (cornerRadius) at both ends.
                let x = min(max(0, q.x), centerDistance ?? 0)
                return min(hypot(q.x, q.y), hypot(q.x - x, q.y) + cornerRadius - neckRadius)
            }
            if kind.usesDiamond {
                // Mirror the cutter across the stock edge. In the first
                // quadrant its nearest side joins the mouth and the tip.
                let x = abs(q.x), y = abs(q.y)
                if x * span.y + y * span.x <= span.x * span.y { return 0 }
                let t = min(1, max(0, ((span.x - x) * span.x + y * span.y) / (span.x * span.x + span.y * span.y)))
                return hypot(x - span.x * (1 - t), y - span.y * t)
            }
            if kind == .hexagon {
                // Reflect into the first quadrant. Only the top flat and the
                // sloping flat can be nearest. The latter has a unit tangent.
                let x = abs(q.x), y = abs(q.y), c = sqrt(3.0) / 2
                if x <= span.x / 2 { return max(0, y - span.y) }
                if c * x + y / 2 <= span.y { return 0 }
                let t = min(span.x, max(0, (span.x - x) / 2 + c * y))
                return hypot(x - span.x + t / 2, y - c * t)
            }
            return hypot(max(0, abs(q.x) - span.x), max(0, abs(q.y) - span.y))
        }

        private var coreVertices: [Point2] {
            if kind == .hexagon { return hexagonOffsets }
            if kind.usesDiamond {
                let h = halfSpan
                return [Point2(h.x, 0), Point2(0, h.y), Point2(-h.x, 0), Point2(0, -h.y)].map { Self.rotate($0, by: rotation) }
            }
            if kind == .round { return [.zero] }
            let h = halfSpan
            let u = Self.rotate(h, by: rotation)
            if kind != .window && !kind.isNotch { return [u, -u] }
            let v = Self.rotate(Point2(-h.x, h.y), by: rotation)
            return [u, v, -u, -v]
        }

        public func edgeGap(to other: Punch) -> Double {
            // Exact union of the head disk and a narrower capsule. Testing
            // both preserves the usable stock on either side of the neck.
            if kind == .keyhole {
                let mid = Point2(along, across) + capOffset / 2
                let head = Punch(id: id, run: run, along: along, across: across, diameter: diameter)
                let neck = Punch(id: id, run: run, along: mid.x, across: mid.y, diameter: 2 * neckRadius,
                                 kind: .slotAlong, centerDistance: centerDistance, rotationDegrees: degrees)
                return min(head.edgeGap(to: other), neck.edgeGap(to: other))
            }
            if other.kind == .keyhole { return other.edgeGap(to: self) }
            let radii = cornerRadius + other.cornerRadius
            let delta = Point2(other.along - along, other.across - across)
            if kind.polygonalCore || other.kind.polygonalCore {
                let a = coreVertices, b = other.coreVertices
                // All cores are centrally symmetric. Test edge normals before
                // taking vertex distances to catch crossing slots and windows.
                func separates(_ edges: [Point2], _ opposite: [Point2]) -> Bool {
                    for i in edges.indices {
                        let side = edges[(i + 1) % edges.count] - edges[i]
                        func projection(_ p: Point2) -> Double { abs(side.x * p.y - side.y * p.x) }
                        let span = opposite.reduce(0.0) { max($0, projection($1)) }
                        if projection(delta) > projection(edges[i]) + span { return true }
                    }
                    return false
                }
                guard separates(a, b) || separates(b, a) else { return -radii }
                let first = a.reduce(Double.infinity) { min($0, other.coreDistance(fromOffset: $1 - delta)) }
                return b.reduce(first) { min($0, coreDistance(fromOffset: $1 + delta)) } - radii
            }
            if rotation == other.rotation {
                let q = Self.rotate(delta, by: -rotation), span = halfSpan + other.halfSpan
                return hypot(max(0, abs(q.x) - span.x), max(0, abs(q.y) - span.y)) - radii
            }
            // First test both pairs of separating axes, including crossed
            // slots whose endpoints are all outside the other opening.
            func separated(_ a: Punch, _ b: Punch) -> Bool {
                let p = Self.rotate(delta, by: -a.rotation)
                let span = a.halfSpan + b.projectedSpan(at: b.rotation - a.rotation)
                return abs(p.x) > span.x || abs(p.y) > span.y
            }
            guard separated(self, other) || separated(other, self) else { return -radii }
            // For disjoint boxes the minimum lies at a vertex of at least one box.
            func nearest(_ a: Punch, _ b: Punch, _ offset: Point2) -> Double {
                let h = a.halfSpan
                let u = Self.rotate(h, by: a.rotation), v = Self.rotate(Point2(h.x, -h.y), by: a.rotation)
                return min(b.coreDistance(fromOffset: offset + u), b.coreDistance(fromOffset: offset - u),
                           b.coreDistance(fromOffset: offset + v), b.coreDistance(fromOffset: offset - v))
            }
            return min(nearest(self, other, -delta), nearest(other, self, delta)) - radii
        }

        /// Walk the perimeter counterclockwise. Each recess turns
        /// clockwise relative to its own edge tangent.
        public func notchEdges(at center: Point2) -> [Curve] {
            guard kind.isNotch else { return [] }
            if kind == .cornerClip {
                let onSide = center + Point2(center.x == 0 ? halfSpan.y : -halfSpan.y, 0)
                let onEnd = center + Point2(0, center.y == 0 ? halfSpan.x : -halfSpan.x)
                return [(center.x == 0) == (center.y == 0) ? .line(onEnd, onSide) : .line(onSide, onEnd)]
            }
            let tangent = kind.isEndNotch ? Point2(0, center.x == 0 ? -1 : 1) : Point2(center.y == 0 ? 1 : -1, 0)
            let inward = Point2(-tangent.y, tangent.x)
            let r = cornerRadius, h = halfSpan
            let entry = center - tangent * (h.x + r)
            let exit = center + tangent * (h.x + r)
            let rise = inward * h.y
            if kind.isVNotch { return [.line(entry, center + rise), .line(center + rise, exit)] }
            let a = entry + rise, b = exit + rise
            if r == 0 { return [.line(entry, a), .line(a, b), .line(b, exit)] }
            let angle = atan2(-tangent.y, -tangent.x)
            if h.x == 0 {
                return [.line(entry, a), .arc(center: center + rise, radius: r, startAngle: angle, sweep: -.pi), .line(b, exit)]
            }
            let first = a + tangent * r, last = b - tangent * r
            let offset = inward * r
            return [.line(entry, a), .arc(center: first, radius: r, startAngle: angle, sweep: -.pi / 2),
                    .line(first + offset, last + offset),
                    .arc(center: last, radius: r, startAngle: angle - .pi / 2, sweep: -.pi / 2), .line(b, exit)]
        }

        public func boundary(at center: Point2) -> [Curve] {
            let r = cornerRadius
            if kind.polygonalCore {
                let corners = coreVertices.map { center + $0 }
                return corners.indices.map { .line(corners[$0], corners[($0 + 1) % corners.count]) }
            }
            guard kind != .round else { return [.circle(center: center, radius: r)] }
            func rotated(_ p: Point2) -> Point2 { Self.rotate(p, by: rotation) }
            if kind == .keyhole {
                let h = neckRadius
                guard h > 0, h < r, (centerDistance ?? 0) > r else { return [] }
                let x = sqrt((r - h) * (r + h)), angle = atan2(h, x)
                let mouth = center + rotated(Point2(x, 0)), cap = center + capOffset
                let normal = rotated(Point2(0, h))
                return [.line(mouth - normal, cap - normal),
                        .arc(center: cap, radius: h, startAngle: rotation - .pi / 2, sweep: .pi),
                        .line(cap + normal, mouth + normal),
                        .arc(center: center, radius: r, startAngle: rotation + angle, sweep: 2 * (.pi - angle))]
            }
            let diagonal = rotated(halfSpan)
            let a = center - diagonal, b = center + diagonal
            if kind == .window || (kind.isNotch && halfSpan.x > 0) {
                let opposite = rotated(Point2(halfSpan.x, -halfSpan.y))
                let c = center + opposite, d = center - opposite
                if r == 0 { return [.line(a, c), .line(c, b), .line(b, d), .line(d, a)] }
                let x = rotated(Point2(r, 0)), y = rotated(Point2(0, r))
                return [.line(a - y, c - y), .arc(center: c, radius: r, startAngle: rotation - .pi / 2, sweep: .pi / 2),
                        .line(c + x, b + x), .arc(center: b, radius: r, startAngle: rotation, sweep: .pi / 2),
                        .line(b + y, d + y), .arc(center: d, radius: r, startAngle: rotation + .pi / 2, sweep: .pi / 2),
                        .line(d - x, a - x), .arc(center: a, radius: r, startAngle: rotation + .pi, sweep: .pi / 2)]
            }
            let normal = rotated(kind == .slotAlong ? Point2(0, r) : Point2(-r, 0))
            let start = rotation - (kind == .slotAlong ? Double.pi / 2 : 0)
            return [.line(a - normal, b - normal),
                    .arc(center: b, radius: r, startAngle: start, sweep: .pi),
                    .line(b + normal, a + normal),
                    .arc(center: a, radius: r, startAngle: start + .pi, sweep: .pi)]
        }
    }

    private let punches: [Punch]?
    public var punchSeeds: [Punch] { punches ?? [] }
    /// Expanded openings are rebuilt on load and are never serialized separately.
    public let cutouts: [Punch]
    private enum CodingKeys: String, CodingKey {
        case width, thickness, insideRadius, kFactor, bendDegrees, flat, punches, flanges
        case openedBends = "unfoldedBends", openedEdges = "unfoldedEdges"
        case radiusOverrides, kFactorOverrides, allowanceOverrides, deductionOverrides
        case runDimensions = "runs", dimensionBasis = "runBasis"
    }

    private static func expanded(_ seeds: [Punch]) throws -> [Punch] {
        var cuts: [Punch] = []
        for seed in seeds {
            guard abs(seed.degrees) <= 360, seed.kind != .round || seed.degrees == 0 else {
                throw ModelInputError("Use a rotation from −360° to 360°. Leave round punches at zero.", fields: .punchRotation(seed.id))
            }
            let skipped = Set(seed.skippedPositions)
            func checkPositions(_ count: Int) throws {
                guard count <= maxPunches, skipped.count == seed.skippedPositions.count,
                      skipped.allSatisfy({ $0 > 1 && $0 <= count }) else {
                    throw ModelInputError("Use up to 64 positions. Skip each position only once, from 2 through the pattern count.", fields: .profile)
                }
                guard cuts.count + count - skipped.count <= maxPunches else {
                    throw ModelInputError("Keep at most 64 active openings across all sheet punches.", fields: .profile)
                }
            }
            if let ring = seed.ring {
                guard seed.grid == nil, (2...maxPunches).contains(ring.count),
                      ring.centerAlong.isFinite, ring.centerAcross.isFinite else {
                    throw ModelInputError("Use a ring of 2 to 64 openings or a grid. Keep the entire sheet within 64 openings.", fields: .profile)
                }
                try checkPositions(ring.count)
                guard ring.sweep != 0, abs(ring.sweep) <= 360 else {
                    throw ModelInputError("Enter a nonzero punch sweep from −360° to 360°.", fields: .punchSweep(seed.id))
                }
                let x = seed.along - ring.centerAlong, y = seed.across - ring.centerAcross
                guard hypot(x, y) > 0 else {
                    throw ModelInputError("Move the first punch away from the center of the ring.", fields: .profile)
                }
                cuts.append(seed)
                let intervals = abs(ring.sweep) == 360 ? ring.count : ring.count - 1
                for i in 1..<ring.count where !skipped.contains(i + 1) {
                    let turn = ring.sweep * Double(i) / Double(intervals)
                    let angle = turn * (.pi / 180)
                    let c = cos(angle), s = sin(angle)
                    cuts.append(seed.copy(id: CADID.derived(from: "sheet/ring/\(seed.id)/\(i)"),
                                          along: ring.centerAlong + x * c - y * s,
                                          across: ring.centerAcross + x * s + y * c,
                                          turn: ring.rotateCopies == true && seed.kind != .round ? turn : 0))
                }
                continue
            }
            let columns = seed.grid?.columns ?? 1, rows = seed.grid?.rows ?? 1
            guard (1...maxPunches).contains(columns), (1...maxPunches).contains(rows) else {
                throw ModelInputError("Use positive counts with at most 64 openings across all sheet punches.", fields: .profile)
            }
            try checkPositions(columns * rows)
            cuts.append(seed)
            guard let grid = seed.grid else { continue }
            guard columns * rows > 1 else {
                throw ModelInputError("Repeat a punch at least twice.", fields: .profile)
            }
            func validPitch(_ value: Double?, count: Int) -> Bool {
                guard let value else { return count == 1 }
                return count > 1 && value.isFinite && value != 0
            }
            guard validPitch(grid.alongPitch, count: columns) else {
                throw ModelInputError("Use a nonzero along pitch only when repeating columns.", fields: .punchAlongPitch(seed.id))
            }
            guard validPitch(grid.acrossPitch, count: rows) else {
                throw ModelInputError("Use a nonzero across pitch only when repeating rows.", fields: .punchAcrossPitch(seed.id))
            }
            if let offset = grid.rowOffset, rows == 1 || !offset.isFinite {
                throw ModelInputError("Use a finite row offset with at least two rows.", fields: .punchRowOffset(seed.id))
            }
            guard abs(grid.angle) <= 360 else {
                throw ModelInputError("Use a grid angle from −360° to 360°.", fields: .punchGridAngle(seed.id))
            }
            let angle = grid.angle * (.pi / 180)
            let c = cos(angle), s = sin(angle)
            for row in 0..<rows {
                let shift = row.isMultiple(of: 2) ? 0 : (grid.rowOffset ?? 0)
                for column in 0..<columns where row != 0 || column != 0 {
                    if skipped.contains(row * columns + column + 1) { continue }
                    // Address by grid position so adding a column preserves later rows' face keys.
                    let id = CADID.derived(from: "sheet/grid/\(seed.id)/\(row)/\(column)")
                    let x = Double(column) * (grid.alongPitch ?? 0) + shift
                    let y = Double(row) * (grid.acrossPitch ?? 0)
                    cuts.append(seed.copy(id: id, along: seed.along + x * c - y * s,
                                          across: seed.across + x * s + y * c))
                }
            }
        }
        guard Set(cuts.map(\.id)).count == cuts.count else {
            throw ModelInputError("Use distinct sheet punch IDs.", fields: .profile)
        }
        return cuts
    }

    public var roundPunches: [Punch] { cutouts.filter { $0.kind == .round } }
    public let width, thickness, insideRadius, kFactor: Double
    public enum RunBasis: String, Codable, Sendable { case tangent, outside }
    private let dimensionBasis: RunBasis?; public var runBasis: RunBasis { dimensionBasis ?? .tangent }
    /// Input lengths are retained exactly. The solid, blank and punches use tangent runs.
    public let runDimensions, runs, bendDegrees: [Double]
    public var outsideLengths: [Double] {
        if runBasis == .outside { return runDimensions }
        var result = runs
        for i in bendDegrees.indices { let offset = setback(at: i); result[i] += offset; result[i + 1] += offset }
        return result
    }
    private let radiusOverrides, kFactorOverrides, allowanceOverrides, deductionOverrides: [Double?]?
    /// The difference between the sum of the two outside legs and their flat length.
    public var bendDeductions: [Double?] { deductionOverrides ?? Array(repeating: nil, count: bendDegrees.count) }
    private static func outsideSetback(_ angle: Double, _ radius: Double, _ thickness: Double) -> Double {
        // At a return or curl each leg reaches the farthest point of the bend along its tangent.
        angle >= .pi ? radius + thickness : (radius + thickness) * tan(angle / 2)
    }
    // A curl can bring adjacent legs back through each other. Check both rectangles in the bend plane.
    private static func curlClears(_ degrees: Double, radius: Double, thickness: Double, before: Double, after: Double) -> Bool {
        let angle = abs(degrees) * .pi / 180, tangent = Point2(cos(angle), sin(angle)), radial = Point2(sin(angle), -cos(angle))
        let outer = radius + thickness
        let incoming = [Point2(0, -radius), Point2(0, -outer), Point2(-before, -radius), Point2(-before, -outer)]
        let outgoing = [radial * radius, radial * outer, radial * radius + tangent * after, radial * outer + tangent * after]
        return [Point2(1, 0), Point2(0, 1), tangent, radial].contains { axis in
            func project(_ p: Point2) -> Double { p.x * axis.x + p.y * axis.y }
            let a = incoming.map(project), b = outgoing.map(project)
            return a.max()! + 1e-7 < b.min()! || b.max()! + 1e-7 < a.min()!
        }
    }
    private func setback(at i: Int) -> Double { Self.outsideSetback(abs(bendDegrees[i]) * .pi / 180, radius(at: i), thickness) }
    private func measuredAllowance(at i: Int) -> Double? {
        deductionOverrides?[i].map { 2 * setback(at: i) - $0 } ?? allowanceOverrides?[i]
    }
    /// Measured development between tangencies, independent of the default K-factor.
    public var bendAllowances: [Double?] { allowanceOverrides ?? Array(repeating: nil, count: bendDegrees.count) }
    /// Only the developed blank uses K. The folded radii and runs are unchanged.
    public var bendKFactors: [Double?] { kFactorOverrides ?? Array(repeating: nil, count: bendDegrees.count) }
    private func factor(at index: Int) -> Double {
        guard let measured = measuredAllowance(at: index) else { return kFactorOverrides?[index] ?? kFactor }
        return min(1, max(0, (measured / (abs(bendDegrees[index]) * .pi / 180) - radius(at: index)) / thickness))
    }
    /// One value per bend. A nil entry follows the sheet's inside radius.
    public var bendRadii: [Double?] { radiusOverrides ?? Array(repeating: nil, count: bendDegrees.count) }
    private func radius(at index: Int) -> Double { radiusOverrides?[index] ?? insideRadius }
    public let flat: Bool; public let flanges: [Flange]?
    private let openedBends: [Int]?
    private let openedEdges: [Edge]?
    /// Partial forming keeps the first strip run or tray base fixed. Flat still
    /// produces the complete blank with the original selection kept for refolding.
    public var unfoldedBends: [Int] { openedBends ?? [] }
    public var unfoldedEdges: [Edge] { openedEdges ?? [] }

    public init(width: Double, thickness: Double, insideRadius: Double, kFactor: Double,
                runs: [Double], bendDegrees: [Double], flat: Bool = false, punches: [Punch] = [],
                bendRadii: [Double?]? = nil, bendKFactors: [Double?]? = nil, bendAllowances: [Double?]? = nil,
                bendDeductions: [Double?]? = nil, runBasis: RunBasis = .tangent, flanges: [Flange]? = nil,
                unfoldedBends: [Int] = [], unfoldedEdges: [Edge] = []) throws {
        guard (0.01...100_000).contains(width), (0.01...1000).contains(thickness),
              (0.01...10_000).contains(insideRadius) else {
            throw ModelInputError("Enter a positive sheet width, thickness and inside radius of at least 0.01 mm.", fields: .amount)
        }
        guard (0...1).contains(kFactor) else {
            throw ModelInputError("Enter a K-factor from 0 to 1.", fields: .amount)
        }
        guard bendDegrees.count <= Self.maxBends, runs.count == bendDegrees.count + 1,
              runs.allSatisfy({ (0.01...100_000).contains($0) }) else {
            throw ModelInputError("Use one more straight run than bends, each at least 0.01 mm, with up to 16 bends.", fields: .profile)
        }
        guard bendDegrees.allSatisfy({ (1...179).contains(abs($0)) || (180...359).contains(abs($0)) }) else {
            throw ModelInputError("Enter 1° to 179° for a bend, 180° for an open hem, or over 180° through 359° for a curl. Use either sign.", fields: .profile)
        }
        if let bendRadii {
            guard bendRadii.count == bendDegrees.count, bendRadii.compactMap({ $0 }).allSatisfy({ (0.01...10_000).contains($0) }) else {
                throw ModelInputError("Use a default or an inside radius from 0.01 to 10,000 mm for each bend.", fields: .profile)
            }
        }
        if let bendKFactors {
            guard bendKFactors.count == bendDegrees.count, bendKFactors.compactMap({ $0 }).allSatisfy({ (0...1).contains($0) }) else {
                throw ModelInputError("Use the default or a K-factor from 0 to 1 for each bend.", fields: .profile)
            }
        }
        if let bendAllowances {
            guard bendAllowances.count == bendDegrees.count else {
                throw ModelInputError("Use one allowance or a default per bend.", fields: .profile)
            }
            for (i, entry) in bendAllowances.enumerated() {
                guard let measured = entry else { continue }
                guard bendKFactors?[i] == nil else {
                    throw ModelInputError("Choose an allowance or a K-factor for bend \(i + 1).", fields: .profile)
                }
                let angle = abs(bendDegrees[i]) * .pi / 180
                let radius = bendRadii?[i] ?? insideRadius
                let lower = angle * radius, upper = angle * (radius + thickness)
                guard (lower.nextDown...upper.nextUp).contains(measured) else {
                    throw ModelInputError("Bend \(i + 1) allowance must lie between the inside and outside arc lengths (\(Dimensions.format(lower, unit: .mm)) to \(Dimensions.format(upper, unit: .mm)) mm).", fields: .profile)
                }
            }
        }
        if let bendDeductions {
            guard bendDeductions.count == bendDegrees.count else {
                throw ModelInputError("Use one deduction or a default per bend.", fields: .profile)
            }
            for (i, entry) in bendDeductions.enumerated() {
                guard let deduction = entry else { continue }
                guard bendKFactors?[i] == nil, bendAllowances?[i] == nil else {
                    throw ModelInputError("Choose one of K-factor, allowance or deduction for bend \(i + 1).", fields: .profile)
                }
                let angle = abs(bendDegrees[i]) * .pi / 180
                let radius = bendRadii?[i] ?? insideRadius
                let both = 2 * Self.outsideSetback(angle, radius, thickness)
                let low = both - angle * (radius + thickness), high = both - angle * radius
                let margin = 8 * both.ulp
                // Development around a hem or curl can exceed the two
                // outside setbacks, giving a negative deduction.
                guard (angle >= .pi || deduction >= 0), (low - margin...high + margin).contains(deduction) else {
                    throw ModelInputError("Bend \(i + 1) deduction must be between \(Dimensions.format(low, unit: .mm)) and \(Dimensions.format(high, unit: .mm)) mm.", fields: .profile)
                }
            }
        }
        dimensionBasis = runBasis == .tangent ? nil : runBasis
        runDimensions = runs
        var tangents = runs
        let setbacks = bendDegrees.indices.map { i in
            Self.outsideSetback(abs(bendDegrees[i]) * .pi / 180, bendRadii?[i] ?? insideRadius, thickness)
        }
        if runBasis == .outside {
            for (i, offset) in setbacks.enumerated() {
                tangents[i] -= offset
                tangents[i + 1] -= offset
            }
            for (i, length) in tangents.enumerated() where length < 0.01 {
                throw ModelInputError("Outside leg \(i + 1) needs at least 0.01 mm of straight material after bend setbacks.",
                                      fields: .sheetRun(i))
            }
        }
        for i in bendDegrees.indices where abs(bendDegrees[i]) > 180 {
            guard Self.curlClears(bendDegrees[i], radius: bendRadii?[i] ?? insideRadius, thickness: thickness,
                                  before: tangents[i], after: tangents[i + 1]) else {
                throw ModelInputError("Curl \(i + 1) brings its straight legs into contact. Shorten a leg or reduce the turn.",
                                      fields: .sheetBend(i))
            }
        }
        func compactOverrides(_ values: [Double?]?) -> [Double?]? {
            values?.contains(where: { $0 != nil }) == true ? values : nil
        }
        deductionOverrides = compactOverrides(bendDeductions); allowanceOverrides = compactOverrides(bendAllowances)
        kFactorOverrides = compactOverrides(bendKFactors); radiusOverrides = compactOverrides(bendRadii)
        cutouts = try Self.expanded(punches.map { seed in
            guard (1...tangents.count).contains(seed.run) else {
                throw ModelInputError("Choose an existing straight run for each punch.", fields: .profile)
            }
            if seed.kind == .cornerClip && (seed.across != 0 || seed.grid != nil || seed.ring != nil) {
                throw ModelInputError("Place each corner clip on a free corner. Set along and across to zero and omit patterns.", fields: .profile)
            }
            if seed.kind.isEndNotch {
                let atStart = seed.alongReference == .start || seed.alongReference == .outsideStart
                guard seed.along == 0, seed.run == (atStart ? 1 : tangents.count),
                      seed.degrees == 0, seed.ring == nil, seed.grid?.angle ?? 0 == 0,
                      seed.grid?.columns ?? 1 == 1, seed.grid?.rowOffset ?? 0 == 0 else {
                    throw ModelInputError("Place an end notch at the start of the first run or end of the last. Use zero along, one column across and no turn or stagger.", fields: .profile)
                }
            } else if seed.kind.isNotch {
                guard seed.across == 0, seed.degrees == 0,
                      seed.ring == nil, seed.grid?.rows ?? 1 == 1, seed.grid?.angle ?? 0 == 0 else {
                    throw ModelInputError("For an edge notch use zero across and turn. Repeat only along the run in one unrotated row.", fields: .profile)
                }
            }
            let i = seed.run - 1
            return seed.resolved(length: tangents[i], width: width, before: i > 0 ? setbacks[i - 1] : 0,
                                 after: i < setbacks.count ? setbacks[i] : 0)
        })
        for (i, punch) in cutouts.enumerated() {
            if punch.kind.isNotch {
                if punch.kind.usesDiamond && punch.diameter != 0 {
                    throw ModelInputError("Set the diameter to zero for a V-notch or corner clip.", fields: .profile)
                }
                guard let length = punch.windowLength, let depth = punch.windowWidth,
                      length >= 0.02, punch.kind != .cornerClip || length <= width - 0.01,
                      depth >= 0.02, depth <= (punch.kind.isEndNotch ? tangents[punch.run - 1] : width) - 0.01,
                      depth >= punch.cornerRadius + 0.01,
                      length == punch.diameter || length >= punch.diameter + 0.02 else {
                    throw ModelInputError("Leave 0.01 mm at each straight side and the opposite edge. For a U-slot set the diameter equal to the notch length. Otherwise leave at least 0.02 mm of straight bottom.", fields: .profile)
                }
            } else if punch.kind == .window {
                guard let length = punch.windowLength, let width = punch.windowWidth,
                      length >= punch.diameter + 0.02, width >= punch.diameter + 0.02 else {
                    throw ModelInputError("Window length and width must each exceed the corner diameter by at least 0.02 mm.", fields: .profile)
                }
            } else if punch.kind == .keyhole {
                guard punch.windowLength == nil, let neck = punch.windowWidth,
                      neck >= 0.02, punch.diameter >= neck + 0.02,
                      let distance = punch.centerDistance, distance >= punch.cornerRadius + 0.01 else {
                    throw ModelInputError("Use a neck at least 0.02 mm wide and 0.02 mm narrower than the head. Place its end center at least 0.01 mm beyond the head radius and omit window length.", fields: .profile)
                }
            } else if punch.windowLength != nil || punch.windowWidth != nil {
                throw ModelInputError("Only windows and edge notches take length and width. A keyhole uses width alone for its neck.", fields: .profile)
            }
            let slot = punch.kind == .slotAlong || punch.kind == .slotAcross
            guard punch.kind == .keyhole || (slot ? (punch.centerDistance ?? 0) >= 0.02 : punch.centerDistance == nil) else {
                throw ModelInputError("Use a center distance of at least 0.02 mm for slots. Only slots and keyholes take a center distance.", fields: .profile)
            }
            let squareCorners = (punch.kind == .window || punch.kind.isNotch) && punch.diameter == 0
            guard (1...runs.count).contains(punch.run), squareCorners || punch.diameter >= 0.02,
                  punch.fits(runLength: tangents[punch.run - 1], sheetWidth: width) else {
                throw ModelInputError("Punch \(i + 1) needs 0.01 mm clearance to edges and bend tangencies. Use a diameter of at least 0.02 mm, or zero for square window corners.", fields: .profile)
            }
            for other in cutouts.prefix(i) where other.run == punch.run {
                guard punch.edgeGap(to: other) >= 0.01 - 1e-10 else {
                    throw ModelInputError("Punch \(i + 1) needs 0.01 mm clearance from other punches on run \(punch.run).", fields: .profile)
                }
            }
        }
        self.punches = punches.isEmpty ? nil : punches
        self.width = width; self.thickness = thickness; self.insideRadius = insideRadius; self.kFactor = kFactor
        guard Set(unfoldedBends).count == unfoldedBends.count,
              unfoldedBends.allSatisfy({ $0 > 0 && $0 <= bendDegrees.count }),
              Set(unfoldedEdges).count == unfoldedEdges.count,
              Set(unfoldedEdges).isSubset(of: Set((flanges ?? []).map(\.edge))) else {
            throw ModelInputError("Choose each existing strip bend or tray edge only once. Bend numbers start at 1.", fields: .profile)
        }
        openedBends = unfoldedBends.isEmpty ? nil : unfoldedBends.sorted()
        openedEdges = unfoldedEdges.isEmpty ? nil : Edge.allCases.filter(unfoldedEdges.contains)
        self.runs = tangents; self.bendDegrees = bendDegrees; self.flat = flat; self.flanges = flanges
        try validateFlanges()
        if flanges?.contains(where: { $0.windows != nil }) == true { try validateBendWindows() }
        guard flatLength <= 100_000 else {
            throw ModelInputError("Keep the developed length within 100,000 mm.", fields: .profile)
        }
    }

    private static let allowedKeys: Set<String> = [
        "width", "thickness", "insideRadius", "kFactor", "runs", "bendDegrees", "flat", "punches",
        "radiusOverrides", "kFactorOverrides", "allowanceOverrides", "deductionOverrides", "runBasis", "flanges", "unfoldedBends", "unfoldedEdges"
    ]
    public init(from decoder: Decoder) throws {
        let c = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(width: c.get("width"), thickness: c.get("thickness"), insideRadius: c.get("insideRadius"),
                      kFactor: c.get("kFactor"), runs: c.get("runs"), bendDegrees: c.get("bendDegrees"), flat: c.get("flat"),
                      punches: c.get("punches", default: []), bendRadii: c.getPresent("radiusOverrides"),
                      bendKFactors: c.getPresent("kFactorOverrides"), bendAllowances: c.getPresent("allowanceOverrides"),
                      bendDeductions: c.getPresent("deductionOverrides"), runBasis: c.get("runBasis", default: .tangent),
                      flanges: c.getPresent("flanges"), unfoldedBends: c.get("unfoldedBends", default: []),
                      unfoldedEdges: c.get("unfoldedEdges", default: []))
    }

    public var allowances: [Double] {
        bendDegrees.indices.map { i in
            measuredAllowance(at: i) ?? (abs(bendDegrees[i]) * .pi / 180 * (radius(at: i) + factor(at: i) * thickness))
        }
    }
    public var flatLength: Double { runs.reduce(0, +) + allowances.reduce(0, +) + extensionLength(.left) + extensionLength(.right) }
    /// Positions follow the developed blank from the leading edge of the first run.
    public struct BendStation: Sendable, Equatable {
        public let number: Int
        public let degrees, insideRadius, kFactor, allowance, start, end, outsideSetback, deduction: Double
        public var center: Double { end - allowance / 2 }
        public var direction: String { degrees > 0 ? "Up" : "Down" }
        public var openHemGap: Double? { abs(degrees) == 180 ? 2 * insideRadius : nil }
        /// Remaining angle between the two tangent radii, excluding straight legs.
        public var curlOpeningDegrees: Double? { abs(degrees) > 180 ? 360 - abs(degrees) : nil }
    }

    public var bendStations: [BendStation] {
        var x = 0.0
        return allowances.enumerated().map { i, allowance in
            let start = x + runs[i]
            x += runs[i] + allowance
            return BendStation(number: i + 1, degrees: bendDegrees[i], insideRadius: radius(at: i),
                               kFactor: factor(at: i), allowance: allowance, start: start, end: x,
                               outsideSetback: setback(at: i), deduction: deductionOverrides?[i] ?? (2 * setback(at: i) - allowance))
        }
    }
    public var bendCenters: [Double] { bendStations.map(\.center) }

    public func bendCSV() -> Data {
        if flanges != nil {
            var rows = ["Bend,Direction,Angle_deg,X1_mm,Y1_mm,X2_mm,Y2_mm,Allowance_mm,InsideRadius_mm,Thickness_mm,KFactor,Height_mm,Relief_mm,EndRelief_mm"]
            for b in flangeLayout {
                let f = b.flange
                let values = [b.start.x, b.start.y, b.end.x, b.end.y, flangeAllowance(f),
                              f.insideRadius ?? insideRadius, thickness, f.kFactor ?? kFactor, f.height, f.relief, f.trailingRelief]
                let angle = f.degrees.rounded() == f.degrees ? String(Int(abs(f.degrees))) : String(abs(f.degrees))
                rows.append(([f.edge.rawValue, f.up ? "Up" : "Down", angle] + values.map { String($0) }).joined(separator: ","))
            }
            return Data((rows.joined(separator: "\r\n") + "\r\n").utf8)
        }
        let header = "Bend,Direction,Angle_deg,Start_mm,Center_mm,End_mm,Allowance_mm,InsideRadius_mm,Thickness_mm,KFactor,FlatLength_mm,Width_mm,OutsideSetback_mm,Deduction_mm"
        let locale = Locale(identifier: "en_US_POSIX")
        let length = flatLength
        let rows = bendStations.map { bend in
            let values = [bend.degrees, bend.start, bend.center, bend.end, bend.allowance,
                          bend.insideRadius, thickness, bend.kFactor, length, width, bend.outsideSetback, bend.deduction]
            return ([String(bend.number), bend.direction] + values.map { String(format: "%.9f", locale: locale, $0) })
                .joined(separator: ",")
        }
        return Data((([header] + rows).joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// One row per physical opening, numbered as in Blank Layout. Axis
    /// measures the length direction from flat +X, regardless of slot kind.
    public func punchCSV() -> Data {
        let locale = Locale(identifier: "en_US_POSIX")
        func number(_ value: Double) -> String { String(format: "%.9f", locale: locale, value) }
        var rows = ["Punch,Run,Shape,FlatX_mm,FlatY_mm,Along_mm,Across_mm,Length_mm,Width_mm,Radius_mm,Axis_deg,Turn_deg,CenterDistance_mm,Thickness_mm,PunchID"]
        for (index, item) in zip(cutouts, flatPunchCenters).enumerated() {
            let (cut, center) = item
            let length = switch cut.kind {
            case .hexagon: 2 * cut.halfSpan.x
            case .keyhole: cut.diameter + 2 * cut.halfSpan.x
            default: cut.windowLength ?? (cut.diameter + (cut.centerDistance ?? 0))
            }
            let dimensions = [center.x, center.y, cut.along, cut.across, length, cut.windowWidth ?? cut.diameter, cut.cornerRadius]
            var fields = [String(index + 1), String(cut.run), cut.kind.rawValue] + dimensions.map(number)
            let direction = cut.degrees + (cut.kind == .slotAcross || cut.kind.isEndNotch ? 90 : 0)
            fields.append(cut.kind == .round ? "" : number(direction))
            fields.append(cut.kind == .round ? "" : number(cut.degrees))
            fields.append(cut.centerDistance.map(number) ?? "")
            fields += [number(thickness), cut.id.description]
            rows.append(fields.joined(separator: ","))
        }
        for row in flangeLayout {
            for (i, window) in row.windows.enumerated() {
                let cut = window.cut, edge = row.flange.edge
                let angle = edge == .front || edge == .back ? 0.0 : 90.0
                let measures = [window.center.x, window.center.y, cut.along, -cut.baseDepth,
                                cut.width, cut.baseDepth + flangeAllowance(row.flange) + cut.rise, 0, angle, 0]
                let values = [String(rows.count), edge.rawValue, "bendWindow"] + measures.map(number)
                rows.append((values + ["", number(thickness), "\(edge.rawValue)-window-\(i + 1)"]).joined(separator: ","))
            }
            for (i, pair) in zip(row.flange.holes ?? [], row.holes).enumerated() {
                let (h, point) = pair, edge = row.flange.edge.rawValue
                let measures = [point.x, point.y, h.along, h.rise, h.diameter, h.diameter, h.diameter / 2]
                let fields = [String(rows.count), edge, "round"] + measures.map(number)
                rows.append((fields + ["", "", "", number(thickness), "\(edge)-\(i + 1)"]).joined(separator: ","))
            }
        }
        return Data((rows.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// Construct both skins of a tangent line/arc chain. Neutral-axis allowance
    /// affects the blank only; the formed radii are independent of K.
    func profile(id: CADID) -> (section: SketchDraft, frames: [SketchFrame]) {
        var frames: [SketchFrame] = [], curves: [SketchEntity] = []
        func add(_ curve: Curve, _ label: String) {
            curves.append(SketchEntity(curve, id: .derived(from: "sheet/\(id)/\(flat ? "flat" : "folded")/\(label)")))
        }
        let lengths = flat ? [flatLength] : runs, turns = flat ? [] : bendDegrees
        var heading = 0.0, foot = Point2.zero, top = Point2(0, thickness)
        add(.line(top, foot), "start")
        for (i, length) in lengths.enumerated() {
            frames.append(SketchFrame(origin: SIMD3(foot.x, 0, foot.y),
                                      xDirection: SIMD3(cos(heading), 0, sin(heading)), yDirection: SIMD3(0, 1, 0)))
            let delta = Point2(cos(heading), sin(heading)) * length
            add(.line(foot, foot + delta), "a/\(i)"); add(.line(top + delta, top), "b/\(i)")
            foot += delta; top += delta
            guard i < turns.count else { break }
            if unfoldedBends.contains(i + 1) {
                // Keep the two run frames separate for punches, even when they
                // become coplanar. The developed web replaces the annular sector.
                let web = Point2(cos(heading), sin(heading)) * allowances[i]
                add(.line(foot, foot + web), "openedA/\(i)")
                add(.line(top + web, top), "openedB/\(i)")
                foot += web; top += web
                continue
            }
            let angle = turns[i] * .pi / 180, start = heading + (angle > 0 ? -Double.pi / 2 : Double.pi / 2)
            let insideRadius = radius(at: i)
            let a = insideRadius + (angle > 0 ? thickness : 0), b = insideRadius + (angle > 0 ? 0 : thickness)
            let center = foot - Point2(cos(start), sin(start)) * a
            add(.arc(center: center, radius: a, startAngle: start, sweep: angle), "outerA/\(i)")
            add(.arc(center: center, radius: b, startAngle: start + angle, sweep: -angle), "outerB/\(i)")
            let radial = Point2(cos(start + angle), sin(start + angle))
            foot = center + radial * a; top = center + radial * b; heading += angle
        }
        add(.line(foot, top), "end")
        return (SketchDraft(entities: curves), frames)
    }

    public var flatPunchCenters: [Point2] {
        let starts = [0.0] + bendStations.map(\.end)
        return cutouts.map { cut in
            if cut.kind.isEndNotch { return Point2(cut.along == 0 ? 0 : flatLength, cut.across) }
            return Point2(starts[cut.run - 1] + cut.along, cut.across) + blankOrigin
        }
    }

    func makeSolid(id: CADID, using geometry: GeometryService) async throws -> Solid {
        if flanges != nil { return try await traySolid(id: id, geometry: geometry) }
        let layout = profile(id: id)
        let parts = try await geometry.extrude(layout.section, frame: SketchFrame(.xz), start: -width, distance: width)
        guard parts.count == 1, let body = parts.first else {
            throw GeometryFailure(.invalidInput, "The sheet must form one continuous strip.", fields: .profile)
        }
        guard !cutouts.isEmpty else { return body.solid }

        let centers = flat ? flatPunchCenters : cutouts.map { Point2($0.along, $0.across) }
        var tools = [Solid]()
        for (punch, center) in zip(cutouts, centers) {
            try Task.checkCancellation()
            let frame = layout.frames[flat ? 0 : punch.run - 1]
            let key = "sheet/\(id)/punch/\(punch.id)"
            let shapeKey = punch.kind == .slotAlong || punch.kind == .slotAcross ? "slot" : punch.kind.rawValue
            let entities = punch.boundary(at: center).enumerated().map { index, curve in
                // Preserve the four straight wall references when the corner arcs disappear.
                let slot: Int
                if punch.kind.isNotch && punch.diameter > 0 {
                    // Existing square notches name the four flats 0...3.
                    // A full semicircle replaces both arcs and the base.
                    slot = punch.halfSpan.x == 0 ? [1, 8, 3, 9][index] : [0, 4, 1, 5, 2, 6, 3, 7][index]
                } else {
                    slot = punch.kind == .window && punch.diameter == 0 ? 2 * index : index
                }
                return SketchEntity(curve, id: .derived(from: punch.kind == .round ? key : "\(key)/\(shapeKey)/\(slot)"))
            }
            // Stop at the two skins so a close return flange cannot be punched through as well.
            let solids = try await geometry.extrude(SketchDraft(entities: entities), frame: frame, distance: thickness)
            guard solids.count == 1, let tool = solids.first else {
                throw GeometryFailure(.invalidInput, "Check the punch on run \(punch.run).", fields: .profile)
            }
            tools.append(tool.solid)
        }
        return try await geometry.cut(body.solid, with: tools)
    }

    /// Trace the perimeter counterclockwise. A notch replaces the span
    /// at its mouth, including any tangent corner arcs in the same chain.
    public var blankPerimeter: [Curve] {
        if flanges != nil { return trayPerimeter(developed: true) }
        let openings = zip(cutouts, flatPunchCenters).filter { $0.0.kind.isNotch }
        let length = flatLength
        func clip(at corner: Point2) -> Curve? {
            openings.first { $0.0.kind == .cornerClip && $0.1 == corner }?.0.notchEdges(at: corner).first
        }
        var current = clip(at: .zero)?.point(.end) ?? Point2.zero
        var curves: [Curve] = []
        func line(to point: Point2) {
            curves.append(.line(current, point))
            current = point
        }
        for corner in [Point2(length, 0), Point2(length, width), Point2(0, width), .zero] {
            let vertical = current.x == corner.x
            let fixed = vertical ? 0 : 1
            let travel = 1 - fixed
            let forward = corner[travel] > current[travel]
            let row = openings.filter { $0.0.kind != .cornerClip && $0.0.kind.isEndNotch == vertical && $0.1[fixed] == corner[fixed] }
                .sorted { forward ? $0.1[travel] < $1.1[travel] : $0.1[travel] > $1.1[travel] }
            for (notch, center) in row {
                let path = notch.notchEdges(at: center)
                guard let start = path.first?.point(.start), let end = path.last?.point(.end) else { continue }
                line(to: start)
                curves += path
                current = end
            }
            if let bevel = clip(at: corner), let entry = bevel.point(.start), let exit = bevel.point(.end) {
                line(to: entry)
                curves.append(bevel)
                current = exit
            } else {
                line(to: corner)
            }
        }
        return curves
    }

    /// Physical millimeter units. SVG's vertical axis runs down from the top of the sheet.
    public func flatSVG(includeBends: Bool) -> Data {
        let length = flatLength, width = blankWidth
        var lines = [
            #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(length)mm" height="\#(width)mm" viewBox="0 0 \#(length) \#(width)" fill="none" stroke-width="0.12">"#,
            ##"<g id="CUT" stroke="#172133">"##
        ]
        func appendPath(_ corners: [Curve]) {
            let first = corners.first?.point(.start) ?? Point2.zero
            var path = "M \(first.x) \(width - first.y)"
            for curve in corners {
                guard let end = curve.point(.end) else { continue }
                if case .arc(_, let radius, _, let sweep) = curve {
                    path += " A \(radius) \(radius) 0 \(abs(sweep) > .pi ? 1 : 0) \(sweep < 0 ? 1 : 0)"
                } else { path += " L" }
                path += " \(end.x) \(width - end.y)"
            }
            lines.append(#"<path d="\#(path) Z"/>"#)
        }
        let corners = blankPerimeter
        if corners.count == 4 {
            lines.append(#"<rect x="0" y="0" width="\#(length)" height="\#(width)"/>"#)
        } else if corners.allSatisfy({ $0.kind == .line }) {
            let points = corners.compactMap { $0.point(.start) }.map { "\($0.x),\(width - $0.y)" }.joined(separator: " ")
            lines.append(#"<polygon points="\#(points)"/>"#)
        } else {
            appendPath(corners)
        }
        for (punch, center) in zip(cutouts, flatPunchCenters) where !punch.kind.isNotch {
            let radius = punch.cornerRadius
            if punch.kind == .hexagon {
                let points = punch.hexagonOffsets.map { "\(center.x + $0.x),\(width - (center.y + $0.y))" }
                lines.append("<polygon points=\"" + points.joined(separator: " ") + "\"/>")
            } else if punch.kind == .round {
                lines.append(#"<circle cx="\#(center.x)" cy="\#(width - center.y)" r="\#(radius)"/>"#)
            } else if punch.kind == .keyhole {
                appendPath(punch.boundary(at: center))
            } else {
                let half = punch.halfSpan + Point2(repeating: radius)
                let transform = punch.rotation == 0 ? "" : #" transform="rotate(\#(-punch.degrees) \#(center.x) \#(width - center.y))""#
                lines.append(#"<rect\#(transform) x="\#(center.x - half.x)" y="\#(width - center.y - half.y)" width="\#(2 * half.x)" height="\#(2 * half.y)" rx="\#(radius)" ry="\#(radius)"/>"#)
            }
        }
        for row in flangeLayout {
            for window in row.windows { appendPath(window.boundary()) }
            for (h, center) in zip(row.flange.holes ?? [], row.holes) {
                lines.append(#"<circle cx="\#(center.x)" cy="\#(width - center.y)" r="\#(h.diameter / 2)"/>"#)
            }
        }
        lines.append("</g>")
        if includeBends {
            for up in [true, false] {
                let rows = bendStations.filter { ($0.degrees > 0) == up }
                let edges = flangeLayout.filter { $0.flange.up == up }
                guard !rows.isEmpty || !edges.isEmpty else { continue }
                let layer = up ? "BEND_UP" : "BEND_DOWN"
                let ink = up ? "#0B78BC" : "#BA4A13"
                lines.append(#"<g id="\#(layer)" stroke="\#(ink)" stroke-dasharray="2 1">"#)
                for b in edges {
                    lines.append(#"<line id="\#(b.flange.edge.rawValue)" x1="\#(b.start.x)" y1="\#(width - b.start.y)" x2="\#(b.end.x)" y2="\#(width - b.end.y)"/>"#)
                }
                for bend in rows {
                    lines.append(#"<line x1="\#(bend.center)" y1="0" x2="\#(bend.center)" y2="\#(width)"/>"#)
                }
                lines.append("</g>")
            }
        }
        lines.append("</svg>")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    public var blankCutouts: [[Curve]] {
        var holes = zip(cutouts, flatPunchCenters).compactMap { punch, center in
            punch.kind.isNotch ? nil : punch.boundary(at: center)
        }
        for row in flangeLayout {
            for window in row.windows { holes.append(window.boundary()) }
            for (h, center) in zip(row.flange.holes ?? [], row.holes) {
                holes.append([.circle(center: center, radius: h.diameter / 2)])
            }
        }
        return holes
    }

    func flatGeometry(includeBends: Bool) -> (curves: [Curve], layers: [SketchDXF.Layer]) {
        var curves = blankPerimeter + blankCutouts.flatMap { $0 }
        var layers = Array(repeating: SketchDXF.Layer.cut, count: curves.count)
        if includeBends {
            for row in flangeLayout {
                curves.append(.line(row.start, row.end))
                layers.append(row.flange.up ? .up : .down)
            }
            for (x, degrees) in zip(bendCenters, bendDegrees) {
                curves.append(.line(Point2(x, 0), Point2(x, width)))
                layers.append(degrees > 0 ? .up : .down)
            }
        }
        return (curves, layers)
    }

    public func flatDXF(includeBends: Bool) throws -> Data {
        let (curves, layers) = flatGeometry(includeBends: includeBends)
        return try SketchDXF.encodeFlatBlank(curves, layers: layers)
    }
}

extension SheetMetalParameters {
    /// A base edge is also its permanent bend identity. Coordinates follow the
    /// counterclockwise outline, starting at the lower left of the base.
    public enum Edge: String, Codable, CaseIterable, Sendable {
        case front, right, back, left

        var direction: Point2 {
            switch self {
            case .front: Point2(1, 0)
            case .right: Point2(0, 1)
            case .back: Point2(-1, 0)
            case .left: Point2(0, -1)
            }
        }

        var outward: Point2 { Point2(direction.y, -direction.x) }
    }

    public struct Flange: Codable, Equatable, Sendable, Identifiable {
        public struct Hole: Codable, Equatable, Sendable {
            public var along, rise, diameter: Double
            public init(along: Double, rise: Double, diameter: Double) {
                self.along = along; self.rise = rise; self.diameter = diameter
            }
            private static let allowedKeys: Set<String> = ["along", "rise", "diameter"]
            public init(from decoder: Decoder) throws {
                let c = try decoder.wireContainer(requiring: Self.allowedKeys)
                try self.init(along: c.get("along"), rise: c.get("rise"), diameter: c.get("diameter"))
            }
        }

        public enum Dimension: String, CaseIterable, Codable, Sendable {
            case height, degrees, relief, endRelief, insideRadius, kFactor

            public var kind: ParameterKind {
                switch self {
                case .degrees: .angle
                case .kFactor: .number
                default: .length
                }
            }
            public var title: String {
                switch self {
                case .height: "height"
                case .degrees: "angle"
                case .relief: "start relief"
                case .endRelief: "end relief"
                case .insideRadius: "inside radius"
                case .kFactor: "K-factor"
                }
            }
        }

        public func value(_ field: Dimension) -> Double? {
            switch field {
            case .height: height
            case .degrees: degrees
            case .relief: relief
            case .endRelief: endRelief
            case .insideRadius: insideRadius
            case .kFactor: kFactor
            }
        }

        public mutating func set(_ field: Dimension, to value: Double) {
            switch field {
            case .height: height = value
            case .degrees: degrees = value
            case .relief: relief = value
            case .endRelief: endRelief = value
            case .insideRadius: insideRadius = value
            case .kFactor: kFactor = value
            }
        }

        public func resolving(_ resolve: (Dimension, Double) throws -> Double) rethrows -> Self {
            var result = self
            for key in Dimension.allCases {
                if let prior = value(key) { result.set(key, to: try resolve(key, prior)) }
            }
            return result
        }

        public struct Window: Codable, Equatable, Sendable {
            /// Across the bend, from the tangent on each side. Along locates
            /// the center of the opening on the original untrimmed base edge.
            public var along, width, baseDepth, rise: Double

            public init(along: Double, width: Double, baseDepth: Double, rise: Double) {
                self.along = along; self.width = width; self.baseDepth = baseDepth; self.rise = rise
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.wireContainer(requiring: ["along", "width", "baseDepth", "rise"])
                try self.init(along: c.get("along"), width: c.get("width"), baseDepth: c.get("baseDepth"), rise: c.get("rise"))
            }
        }

        public var windows: [Window]?
        public var edge: Edge; public var height, relief: Double; public var holes: [Hole]?
        public var degrees: Double
        public var endRelief, insideRadius, kFactor: Double?
        public var trailingRelief: Double { endRelief ?? relief }
        public var up: Bool { degrees > 0 }
        public var id: Edge { edge }

        public init(edge: Edge, height: Double, relief: Double, holes: [Hole]? = nil,
                    degrees: Double = 90, endRelief: Double? = nil, insideRadius: Double? = nil, kFactor: Double? = nil,
                    windows: [Window]? = nil) {
            self.windows = windows?.isEmpty == false ? windows : nil
            self.degrees = degrees; self.endRelief = endRelief
            self.insideRadius = insideRadius; self.kFactor = kFactor
            self.edge = edge; self.height = height; self.relief = relief; self.holes = holes
        }
        private static let allowedKeys: Set<String> = ["edge", "height", "relief", "holes", "windows", "degrees", "endRelief", "insideRadius", "kFactor"]
        private enum CodingKeys: String, CodingKey { case edge, height, relief, holes, windows, degrees, endRelief, insideRadius, kFactor }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(edge, forKey: .edge); try c.encode(height, forKey: .height); try c.encode(relief, forKey: .relief)
            try c.encodeIfPresent(holes, forKey: .holes)
            try c.encodeIfPresent(windows, forKey: .windows)
            if degrees != 90 { try c.encode(degrees, forKey: .degrees) }
            try c.encodeIfPresent(endRelief, forKey: .endRelief)
            try c.encodeIfPresent(insideRadius, forKey: .insideRadius)
            try c.encodeIfPresent(kFactor, forKey: .kFactor)
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(edge: c.get("edge"), height: c.get("height"), relief: c.get("relief"), holes: c.getPresent("holes"),
                          degrees: c.get("degrees", default: 90), endRelief: c.getPresent("endRelief"),
                          insideRadius: c.getPresent("insideRadius"), kFactor: c.getPresent("kFactor"), windows: c.getPresent("windows"))
        }
    }

    public func flangeAllowance(_ f: Flange) -> Double {
        abs(f.degrees) * (.pi / 180) * ((f.insideRadius ?? insideRadius) + thickness * (f.kFactor ?? kFactor))
    }
    public var blankWidth: Double { width + extensionLength(.front) + extensionLength(.back) }
    public var bendCount: Int { bendDegrees.count + (flanges?.count ?? 0) }
    public var punchCount: Int { cutouts.count + (flanges ?? []).reduce(0) { $0 + ($1.holes?.count ?? 0) + ($1.windows?.count ?? 0) } }

    private func extensionLength(_ edge: Edge) -> Double {
        flanges?.first(where: { $0.edge == edge }).map { $0.height + flangeAllowance($0) } ?? 0
    }
    private var blankOrigin: Point2 { Point2(extensionLength(.left), extensionLength(.front)) }
    private func corner(_ edge: Edge) -> Point2 {
        switch edge { case .front: .zero; case .right: Point2(runs[0], 0); case .back: Point2(runs[0], width); case .left: Point2(0, width) }
    }
    private func span(_ edge: Edge) -> Double { edge == .front || edge == .back ? runs[0] : width }

    private func validateFlanges() throws {
        guard let flanges else { return }
        guard runs.count == 1, runBasis == .tangent, !flanges.isEmpty, flanges.count <= 4,
              Set(flanges.map(\.edge)).count == flanges.count, cutouts.allSatisfy({ $0.kind == .round }),
              punchCount <= Self.maxPunches, blankWidth <= 100_000 else {
            throw ModelInputError("Use one tangent base, one to four distinct edges and at most 64 openings. Keep the blank within 100,000 mm.", fields: .profile)
        }
        for f in flanges {
            let length = span(f.edge)
            guard (1...179).contains(abs(f.degrees)) else {
                throw ModelInputError("Use an angle from 1° to 179° on the \(f.edge.rawValue) flange. Use a negative angle to fold down.", fields: .profile)
            }
            guard (0.01...10_000).contains(f.insideRadius ?? insideRadius), (0...1).contains(f.kFactor ?? kFactor) else {
                throw ModelInputError("Use an inside radius from 0.01 to 10,000 mm and a K-factor from 0 to 1 on the \(f.edge.rawValue) flange.", fields: .profile)
            }
            guard (0.01...100_000).contains(f.height), f.relief >= 0.01, f.trailingRelief >= 0.01,
                  length - f.relief - f.trailingRelief >= 0.01 else {
                throw ModelInputError("The \(f.edge.rawValue) flange needs positive height and at least 0.01 mm between its two end reliefs.", fields: .profile)
            }
            let holes = f.holes ?? []
            for (i, h) in holes.enumerated() {
                let margin = h.diameter * 0.5 + 0.01
                guard h.diameter >= 0.02, h.along >= f.relief + margin, length - h.along >= f.trailingRelief + margin,
                      min(h.rise, f.height - h.rise) >= margin, h.along.isFinite, h.rise.isFinite else {
                    throw ModelInputError("Keep hole \(i + 1) on the \(f.edge.rawValue) flange clear of the bend, top edge and both reliefs.", fields: .profile)
                }
                for other in holes.prefix(i) {
                    guard hypot(other.along - h.along, other.rise - h.rise) >= margin + other.diameter * 0.5 else {
                        throw ModelInputError("Separate the holes on the \(f.edge.rawValue) flange by at least 0.01 mm.", fields: .profile)
                    }
                }
            }
        }
    }

    private func validateBendWindows() throws {
        let layout = flangeLayout
        let openings = layout.flatMap(\.windows)
        guard !openings.isEmpty else { return }
        var circles: [(Point2, Double)] = zip(flatPunchCenters, cutouts).map { ($0, $1.diameter / 2) }
        for row in layout {
            circles += zip(row.holes, row.flange.holes ?? []).map { ($0, $1.diameter / 2) }
            for window in row.windows {
                let f = row.flange, cut = window.cut
                let depth = f.edge == .front || f.edge == .back ? width : runs[0]
                guard cut.along.isFinite, cut.width >= 0.02,
                      cut.baseDepth >= 0.01, cut.baseDepth <= depth - 0.01,
                      cut.rise >= 0.01, cut.rise <= f.height - 0.01,
                      cut.along - cut.width / 2 >= f.relief + 0.01,
                      cut.along + cut.width / 2 <= span(f.edge) - f.trailingRelief - 0.01 else {
                    throw ModelInputError("Keep the \(f.edge.rawValue) bend window inside both reliefs. Extend it at least 0.01 mm onto each face and leave 0.01 mm to the free edges.", fields: .profile)
                }
            }
        }
        for (i, cut) in openings.enumerated() {
            guard circles.allSatisfy({ cut.clearance(from: $0.0) >= $0.1 + 0.01 }),
                  openings.prefix(i).allSatisfy({ cut.gap(to: $0) >= 0.01 }) else {
                throw ModelInputError("Keep 0.01 mm between bend windows and other openings on the developed blank.", fields: .profile)
            }
        }
    }

    public struct WindowLayout: Sendable {
        public let cut: Flange.Window
        public let center, half: Point2

        public func boundary(offset: Point2 = .zero) -> [Curve] {
            let a = center + offset - half, b = center + offset + half
            let lowerRight = Point2(b.x, a.y), upperLeft = Point2(a.x, b.y)
            return [.line(a, lowerRight), .line(lowerRight, b), .line(b, upperLeft), .line(upperLeft, a)]
        }

        func clearance(from point: Point2) -> Double {
            let d = point - center
            return hypot(max(0, abs(d.x) - half.x), max(0, abs(d.y) - half.y))
        }

        func gap(to other: Self) -> Double {
            let d = other.center - center
            return hypot(max(0, abs(d.x) - half.x - other.half.x), max(0, abs(d.y) - half.y - other.half.y))
        }
    }

    public struct FlangeLayout: Sendable {
        public let flange: Flange
        public let start, end: Point2
        public let holes: [Point2]
        public let windows: [WindowLayout]
    }

    public var flangeLayout: [FlangeLayout] {
        (flanges ?? []).map { f in
            let edge = f.edge
            let origin = blankOrigin + corner(edge)
            let allowance = flangeAllowance(f)
            let mid = origin + edge.outward * (allowance * 0.5)
            let centers = (f.holes ?? []).map { h in
                origin + edge.direction * h.along + edge.outward * (allowance + h.rise)
            }
            let windows = (f.windows ?? []).map { cut in
                let extent = allowance + cut.baseDepth + cut.rise
                let c = origin + edge.direction * cut.along + edge.outward * (extent / 2 - cut.baseDepth)
                let half = edge == .front || edge == .back ? Point2(cut.width, extent) : Point2(extent, cut.width)
                return WindowLayout(cut: cut, center: c, half: half * 0.5)
            }
            return FlangeLayout(flange: f, start: mid + edge.direction * f.relief,
                                end: mid + edge.direction * (span(edge) - f.trailingRelief), holes: centers, windows: windows)
        }
    }

    private func trayPerimeter(developed: Bool) -> [Curve] {
        var points: [Point2] = []
        for edge in Edge.allCases {
            let start = corner(edge) + (developed ? blankOrigin : .zero)
            points.append(start)
            guard developed || unfoldedEdges.contains(edge), let f = flanges?.first(where: { $0.edge == edge }) else { continue }
            let a = start + edge.direction * f.relief
            let b = start + edge.direction * (span(edge) - f.trailingRelief)
            let extensionVector = edge.outward * (flangeAllowance(f) + f.height)
            points += [a, a + extensionVector, b + extensionVector, b]
        }
        return points.indices.map { .line(points[$0], points[($0 + 1) % points.count]) }
    }

    private func traySolid(id: CADID, geometry: GeometryService) async throws -> Solid {
        func vector(_ p: Point2, _ z: Double = 0) -> SIMD3<Double> { .init(p.x, p.y, z) }
        func extrude(_ curves: [Curve], key: String, frame: SketchFrame, depth: Double) async throws -> Solid {
            let entities = curves.enumerated().map { i, curve in
                SketchEntity(curve, id: .derived(from: "sheet/\(id)/tray/\(key)/\(i)"))
            }
            let result = try await geometry.extrude(SketchDraft(entities: entities), frame: frame, distance: depth)
            guard result.count == 1, let body = result.first else {
                throw GeometryFailure(.invalidInput, "The tray must form one continuous sheet.", fields: .profile)
            }
            return body.solid
        }
        var outline = trayPerimeter(developed: flat)
        for h in cutouts {
            outline.append(.circle(center: Point2(h.along, h.across) + (flat ? blankOrigin : .zero), radius: h.diameter / 2))
        }
        for row in flangeLayout where flat || unfoldedEdges.contains(row.flange.edge) {
            for window in row.windows { outline += window.boundary(offset: flat ? .zero : -blankOrigin) }
            for (hole, point) in zip(row.flange.holes ?? [], row.holes) {
                outline.append(.circle(center: flat ? point : point - blankOrigin, radius: hole.diameter / 2))
            }
        }
        let base = try await extrude(outline, key: flat ? "blank" : "base", frame: SketchFrame(.xy), depth: thickness)
        let sides = flanges ?? []
        // Past 90°, a return may cross another wall even when the developed
        // outlines are disjoint. Check those pairs in the folded state for both forms.
        func needsCheck(_ a: Flange, _ b: Flange) -> Bool {
            a.edge != b.edge && a.up == b.up && max(abs(a.degrees), abs(b.degrees)) > 90
        }
        var walls: [(Flange, Solid)] = []
        var windowTools: [Solid] = []
        for f in sides {
            if (flat || unfoldedEdges.contains(f.edge)) && !sides.contains(where: { needsCheck($0, f) }) { continue }
            try Task.checkCancellation()
            let edge = f.edge, origin = corner(edge), length = span(edge)
            let axis = vector(edge.outward), up = SIMD3<Double>(0, 0, 1)
            let r = f.insideRadius ?? insideRadius, outer = r + thickness
            let sign: Double = f.up ? 1 : -1
            let angle = abs(f.degrees) * (.pi / 180)
            let cosine = abs(f.degrees) == 90 ? 0 : cos(angle)
            let sine = sin(angle)
            // Mirror about the mid-plane for a down bend. The arc profile
            // is shared with the drill frame to keep holes normal to the leg.
            let center = Point2(0, f.up ? outer : -r)
            let radial = Point2(sine, -sign * cosine)
            let tangent = Point2(cosine, sign * sine)
            let a = center + radial * outer, b = center + radial * r
            func profile(_ height: Double, baseDepth: Double = 0) -> [Curve] {
                let tip = tangent * height, start = -sign * Double.pi / 2
                let inner = Point2(0, f.up ? thickness : 0), outerStart = Point2(0, f.up ? 0 : thickness)
                let intoBase = Point2(-baseDepth, 0)
                let closure: [Curve] = baseDepth == 0 ? [.line(inner, outerStart)] :
                    [.line(inner, inner + intoBase), .line(inner + intoBase, outerStart + intoBase), .line(outerStart + intoBase, outerStart)]
                return [
                    .arc(center: center, radius: outer, startAngle: start, sweep: sign * angle),
                    .line(a, a + tip), .line(a + tip, b + tip), .line(b + tip, b),
                    .arc(center: center, radius: r, startAngle: start + sign * angle, sweep: -sign * angle)
                ] + closure
            }
            let section = profile(f.height)
            if !flat && !unfoldedEdges.contains(edge) {
                // Cut only the material swept by the web. A through-all box could
                // nick the opposite return or leave a crescent in the bend.
                for (i, window) in (f.windows ?? []).enumerated() {
                    let point = origin + edge.direction * (window.along + window.width / 2)
                    let plane = SketchFrame(origin: vector(point), xDirection: axis, yDirection: up)
                    let tool = try await extrude(profile(window.rise, baseDepth: window.baseDepth),
                                                 key: "\(edge.rawValue)/window/\(i)", frame: plane, depth: window.width)
                    windowTools.append(tool)
                }
            }
            let end = origin + edge.direction * (length - f.trailingRelief)
            let frame = SketchFrame(origin: vector(end), xDirection: axis, yDirection: up)
            var wall = try await extrude(section, key: edge.rawValue, frame: frame, depth: length - f.relief - f.trailingRelief)
            let skin = f.up ? b : a
            let drill = SketchFrame(origin: vector(origin, skin.y) + axis * skin.x,
                                    xDirection: vector(edge.direction), yDirection: axis * tangent.x + up * tangent.y)
            var tools: [Solid] = []
            for (index, h) in (f.holes ?? []).enumerated() {
                let circle = Curve.circle(center: Point2(h.along, h.rise), radius: h.diameter * 0.5)
                tools.append(try await extrude([circle], key: "\(edge.rawValue)/hole/\(index)", frame: drill, depth: thickness))
            }
            if !tools.isEmpty { wall = try await geometry.cut(wall, with: tools) }
            for (other, previous) in walls where needsCheck(other, f) {
                let clearance = try await geometry.clearance(between: wall, and: previous, includeOverlapMesh: false)
                guard clearance.distance > 1e-6 && clearance.overlapVolume == 0 else {
                    throw ModelInputError("The \(other.edge.rawValue) and \(edge.rawValue) flanges meet when folded. Shorten a leg, reduce its bend angle or increase its end relief.", fields: .profile)
                }
            }
            walls.append((f, wall))
        }
        if flat { return base }
        let formed = walls.filter { !unfoldedEdges.contains($0.0.edge) }.map(\.1)
        if formed.isEmpty { return base }
        let tray = try await geometry.joinProfile(stocks: [base], tools: formed).solid
        return windowTools.isEmpty ? tray : try await geometry.cut(tray, with: windowTools)
    }
}
