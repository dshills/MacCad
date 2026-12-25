import Accelerate
import Foundation
@_spi(Spatial) import MacCadSketch
import simd

/// A chain of dimensioned stations in component coordinates. Relations act on
/// the incoming chord. Explicit constraints can couple any stations.
public struct SpatialSketch: Codable, Sendable, Equatable {
    public typealias Point = SIMD3<Double>
    public enum Relation: String, CaseIterable, Codable, Sendable {
        case free, x, y, z, xy, xz, yz, parallel, perpendicular, angle
    }
    /// One-based station references. A linked station's point is the
    /// translation after the construction, in component coordinates.
    public struct Link: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case offset, between, mirror, rotate }
        public enum Axis: String, Codable, CaseIterable, Sendable {
            case x,y,z
            public var direction: Point {
                switch self { case .x: [1,0,0]; case .y: [0,1,0]; case .z: [0,0,1] }
            }
        }
        public var kind: Kind; public var source: Int; public var pivot: Int?
        public var axis: Axis?; public var degrees, fraction: Double?

        public init(_ kind: Kind, source: Int, pivot: Int? = nil, axis: Axis? = nil,
                    degrees: Double? = nil, fraction: Double? = nil) {
            self.kind = kind; self.source = source; self.pivot = pivot
            self.axis = axis; self.degrees = degrees; self.fraction = fraction
        }

        func origin(_ points: [Point]) throws -> Point {
            let number = points.count + 1
            guard source > 0, source <= points.count,
                  pivot.map({ $0 > 0 && $0 <= points.count && $0 != source }) ?? true,
                  (kind == .rotate) == (degrees != nil),
                  (kind == .between) == (fraction != nil),
                  (kind == .mirror || kind == .rotate) == (axis != nil),
                  kind != .offset || pivot == nil else {
                throw SketchError.invalid("Check the link at station \(number). Choose distinct earlier stations and only the fields for this construction.")
            }
            let start = points[source-1], center = pivot.map { points[$0-1] } ?? .zero
            switch kind {
            case .offset: return start
            case .between:
                guard let fraction, pivot != nil, (0...1).contains(fraction) else {
                    throw SketchError.invalid("Station \(number) needs a second station and a fraction from 0 to 1.")
                }
                return start + (center-start)*fraction
            case .mirror:
                let normal = axis!.direction
                return start - 2 * simd_dot(start-center,normal) * normal
            case .rotate:
                guard let degrees, abs(degrees) <= 360 else {
                    throw SketchError.invalid("Station \(number) needs a rotation within ±360°.")
                }
                return center + simd_quatd(angle: degrees * .pi / 180, axis: axis!.direction).act(start-center)
            }
        }
    }

    public struct Station: Codable, Equatable, Sendable {
        public var link: Link?; public var point: Point; public var relation: Relation?
        public var length: Double?; public var tangent: Point?; public var bendRadius: Double?
        public var reference: Int?; public var equalLength: Bool?; public var angleDegrees: Double?
        public init(_ p: Point, relation: Relation? = nil, length: Double? = nil, tangent: Point? = nil,
                    bendRadius: Double? = nil, reference: Int? = nil, equalLength: Bool? = nil, angleDegrees: Double? = nil,
                    link: Link? = nil) {
            self.link = link; self.bendRadius = bendRadius; self.reference = reference
            self.equalLength = equalLength; self.angleDegrees = angleDegrees
            point = p; self.relation = relation; self.length = length; self.tangent = tangent
        }
    }
    public struct Pin: Codable, Equatable, Sendable {
        public var source: CADID; public var u, v, offset: Double; public var station: Int?; public var translation: Point?

        public init(source: CADID, station: Int, translation: Point = .zero) {
            self.init(source: source, u: 0, v: 0); self.station = station; self.translation = translation
        }

        private enum CodingKeys: CodingKey { case source, u, v, offset, station, translation }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            let source = try c.decode(CADID.self, forKey:.source)
            if let number = try c.decodeIfPresent(Int.self, forKey:.station) {
                self.init(source:source, station:number,
                          translation:try c.decodeIfPresent(Point.self, forKey:.translation) ?? .zero)
                guard try c.decodeIfPresent(Double.self, forKey:.u) ?? 0 == 0,
                      try c.decodeIfPresent(Double.self, forKey:.v) ?? 0 == 0,
                      try c.decodeIfPresent(Double.self, forKey:.offset) ?? 0 == 0 else {
                    throw SketchError.invalid("A skeleton pin uses a station and translation only.")
                }
            } else {
                guard !c.contains(.translation) else { throw SketchError.invalid("Choose a station for this translation.") }
                try self.init(source:source, u:c.decode(Double.self, forKey:.u), v:c.decode(Double.self, forKey:.v),
                              offset:c.decode(Double.self, forKey:.offset))
            }
        }
        public init(source: CADID, u: Double, v: Double, offset: Double = 0) {
            self.source = source; self.u = u; self.v = v; self.offset = offset
        }
    }

    public struct Constraint: Codable, Equatable, Sendable {
        public enum Kind: String, CaseIterable, Codable, Sendable {
            case fixed, fixX, fixY, fixZ, distance, deltaX, deltaY, deltaZ, coincident
            case midpoint, pointOnLine, equalLength, parallel, perpendicular, angle, coplanar

            public var stationCount: Int {
                switch self {
                case .fixed, .fixX, .fixY, .fixZ: 1
                case .distance, .deltaX, .deltaY, .deltaZ, .coincident: 2
                case .midpoint, .pointOnLine: 3
                case .equalLength, .parallel, .perpendicular, .angle, .coplanar: 4
                }
            }
            public var needsValue: Bool {
                switch self {
                case .fixX, .fixY, .fixZ, .distance, .deltaX, .deltaY, .deltaZ, .angle: true
                default: false
                }
            }
        }
        public var kind: Kind
        /// One-based station numbers. Paired segments may share an endpoint.
        public var stations: [Int]; public var value: Double?; public var point: Point?; public var pin: Pin?
        public init(_ kind: Kind, stations: [Int], value: Double? = nil, point: Point? = nil, pin: Pin? = nil) {
            self.kind = kind; self.stations = stations; self.value = value; self.point = point; self.pin = pin
        }

        fileprivate func validate(number:Int, count:Int) throws {
            let c = self, label = "#\(number) \(kind.rawValue)"
            let ids = c.stations
            guard ids.count == c.kind.stationCount, ids.allSatisfy({ $0 > 0 && $0 <= count }) else {
                throw SketchError.invalid("Constraint \(label) needs \(c.kind.stationCount) station numbers within the sketch.")
            }
            let paired = ids.count == 4 && c.kind != .coplanar
            guard paired ? ids[0] != ids[1] && ids[2] != ids[3] : Set(ids).count == ids.count else {
                throw SketchError.invalid("Use distinct station numbers for each segment in constraint \(label).")
            }
            guard c.kind.needsValue == (c.value != nil), (c.kind == .fixed) == (c.point != nil),
                  abs(c.value ?? 0) < 2e6, simd_length(c.point ?? .zero) < 1e6,
                  c.kind != .distance || (c.value ?? 0) > 1e-6,
                  c.kind != .angle || ((c.value ?? 0) > 0 && (c.value ?? 0) < 180) else {
                throw SketchError.invalid("Check the target for constraint \(label). Use a positive distance, angle between 0° and 180°, or a valid position.")
            }
            if let pin = c.pin {
                guard c.kind == .fixed, pin.u.isFinite, pin.v.isFinite, abs(pin.offset) < 1e6,
                      (1...64).contains(pin.station ?? 1), simd_length(pin.translation ?? .zero) < 1e6 else {
                    throw SketchError.invalid("Only fixed points accept a finite surface pin (constraint \(label)).")
                }
            }
        }
    }

    public var pinSources: [CADID] {
        var seen = Set<CADID>()
        return (constraints ?? []).compactMap { $0.pin?.source }.filter { seen.insert($0).inserted }
    }

    public struct Solution: Codable, Equatable, Sendable {
        public let points: [Point]
        public let degreesOfFreedom, rank: Int
        /// Numbers of explicit constraints that add no independent rows.
        public let redundant: [Int]
        /// Dimension of the allowed local motion of each station, from 0 to 3.
        public let mobility: [Int]
        public let iterations: Int
        public let maxResidual: Double
    }

    public var constraints: [Constraint]?
    public var stations: [Station]
    public var smooth: Bool
    public var closed: Bool

    public init(_ stations: [Station], smooth: Bool = true, closed: Bool = false, constraints: [Constraint]? = nil) {
        self.constraints = constraints
        self.stations = stations; self.smooth = smooth; self.closed = closed
    }

    public func solved() throws -> [Point] {
        guard constraints?.isEmpty == false else { return try sequential() }
        if let direct = try lockedPositions() { return direct.points }
        return try SpatialSystem(self).fit().points
    }

    public func solve() throws -> Solution {
        if let direct = try lockedPositions() { return direct }
        if constraints?.isEmpty != false && stations.allSatisfy({ $0.link == nil }) {
            // The directed chain is triangular. With no anchors each point
            // can translate freely, regardless of the internal dimensions.
            let points = try sequential()
            var rank = 0
            for s in stations {
                switch s.relation ?? .free {
                case .free: break
                case .x,.y,.z,.parallel: rank += 2
                case .xy,.xz,.yz,.perpendicular,.angle: rank += 1
                }
                if s.length != nil || s.equalLength == true { rank += 1 }
            }
            return Solution(points:points,degreesOfFreedom:3*stations.count-rank,rank:rank,redundant:[],
                            mobility:Array(repeating:3,count:points.count),iterations:0,maxResidual:0)
        }
        return try SpatialSystem(self).solution()
    }

    /// Drag is a temporary objective. It never outranks a dimensional constraint.
    public mutating func drag(station: Int, to target: Point) throws {
        guard station > 0, station <= stations.count, simd_length(target) < 1e6 else {
            throw SketchError.invalid("Choose a valid station and a finite drag position.")
        }
        let points: [Point]
        if let direct = try lockedPositions(drag:(station-1,target)) {
            points = direct.points
        } else {
            points = try SpatialSystem(self).fit(drag:(station-1,target)).points
        }
        var edited = self
        for i in stations.indices where stations[i].link == nil { edited.stations[i].point = points[i] }
        _ = try edited.samples()
        self = edited
    }

    /// A sketch with only coordinate locks or surface pins needs no matrix.
    /// Apply each lock before checking for collapsed incoming legs so pins
    /// can supply all the station positions, even with identical seed points.
    private func lockedPositions(drag:(Int,Point)? = nil) throws -> Solution? {
        let rules = constraints ?? []
        guard stations.count <= 64, !rules.isEmpty, rules.count <= 128,
              stations.allSatisfy({ $0.link == nil && ($0.relation ?? .free) == .free &&
                  $0.length == nil && $0.equalLength != true }),
              rules.allSatisfy({ [.fixed,.fixX,.fixY,.fixZ].contains($0.kind) }) else { return nil }
        var copy = self
        if let (i,target) = drag { copy.stations[i].point = target }
        var locks = [Int](repeating:0,count:3*stations.count)
        var redundant = [Int]()
        for (n,c) in rules.enumerated() {
            try c.validate(number:n+1,count:stations.count)
            let i = c.stations[0]-1
            let axis = c.kind == .fixX ? 0 : c.kind == .fixY ? 1 : 2
            var added = false
            for k in 0..<3 where c.kind == .fixed || k == axis {
                let previous = locks[3*i+k]
                let value = c.point?[k] ?? c.value!
                if previous != 0 {
                    guard abs(copy.stations[i].point[k]-value) <= 1e-9 else {
                        throw SketchError.invalid("Conflicting targets at station \(i+1) in constraints #\(previous) and #\(n+1).")
                    }
                } else {
                    copy.stations[i].point[k] = value
                    locks[3*i+k] = n+1
                    added = true
                }
            }
            if !added { redundant.append(n+1) }
        }
        let points = try copy.sequential()
        let mobility = points.indices.map { i in (0..<3).filter { locks[3*i+$0] == 0 }.count }
        let degrees = mobility.reduce(0,+)
        return Solution(points:points,degreesOfFreedom:degrees,rank:locks.count-degrees,
                        redundant:redundant,mobility:mobility,iterations:0,maxResidual:0)
    }

    fileprivate func sequential() throws -> [Point] {
        guard ((closed ? 3 : 2)...64).contains(stations.count) else {
            throw SketchError.invalid("Choose up to 64 stations, at least two for a path or three for a loop.")
        }
        var result: [Point] = []
        for (i, station) in stations.enumerated() {
            var p = station.point
            guard simd_length(p) < 1e6 else { throw SketchError.invalid("Enter finite XYZ coordinates within the workspace.") }
            if let t = station.tangent {
                guard smooth, simd_length(t) > 1e-6, simd_length(t) < 1e6 else {
                    throw SketchError.invalid("Provide a nonzero tangent vector on a smooth path.")
                }
            }
            let relation = station.relation ?? .free
            if let link = station.link {
                guard relation == .free, station.length == nil, station.equalLength != true else {
                    throw SketchError.invalid("Station \(i+1) is driven by a link. Remove the chord constraint or unlink it.")
                }
                p += try link.origin(result)
            }
            let needsReference = [.angle, .parallel, .perpendicular].contains(relation) || station.equalLength == true
            guard (station.bendRadius == nil || !smooth), (relation == .angle) == (station.angleDegrees != nil),
                  station.reference == nil || needsReference, station.equalLength != true || station.length == nil else {
                throw SketchError.invalid("Station \(i+1) has conflicting bend or dimension settings.")
            }
            let end = station.reference ?? i
            if needsReference && (end < 2 || end > i) {
                throw SketchError.invalid("Station \(i+1) must reference an earlier leg by its ending station.")
            }
            let reference = needsReference ? result[end-1] - result[end-2] : Point.zero
            if let last = result.last {
                var d = p - last
                switch station.relation ?? .free {
                case .free: break
                case .x: d = Point(d.x,0,0)
                case .y: d = Point(0,d.y,0)
                case .z: d = Point(0,0,d.z)
                case .xy: d.z = 0
                case .xz: d.y = 0
                case .yz: d.x = 0
                case .parallel, .perpendicular, .angle:
                    let u = simd_normalize(reference)
                    let projection = simd_dot(d,u) * u
                    if relation == .angle {
                        let side = d - projection
                        guard let degrees = station.angleDegrees, degrees > 0, degrees < 180, simd_length(side) > 1e-6 else {
                            throw SketchError.invalid("Set a turn between 0° and 180° and move the point off the reference line.")
                        }
                        let angle = degrees * .pi / 180
                        d = simd_length(d) * (cos(angle)*u + sin(angle)*simd_normalize(side))
                    } else {
                        d = relation == .parallel ? projection : d - projection
                    }
                }
                guard simd_length(d) > 1e-6 else { throw SketchError.invalid("The constraints collapse segment \(i). Move its endpoint.") }
                if let l = station.equalLength == true ? simd_length(reference) : station.length {
                    guard l > 1e-6, l < 1e6 else { throw SketchError.invalid("Enter a positive chord length.") }
                    d = simd_normalize(d) * l
                }
                p = last + d
            } else if station.length != nil || (station.relation ?? .free) != .free {
                throw SketchError.invalid("The first station anchors the path and has no incoming segment.")
            }
            guard simd_length(p) < 1e6 else { throw SketchError.invalid("The solved path exceeds the workspace.") }
            result.append(p)
        }
        if closed && simd_distance(result[0],result.last!) < 1e-6 {
            throw SketchError.invalid("Remove the duplicate endpoint. Close loop adds the last segment.")
        }
        return result
    }

    public struct Bend: Codable, Equatable, Sendable {
        public let station: Int
        public let radiusMM, turnDegrees, arcLengthMM: Double
        public let start, end, center, normal: Point

        public func position(_ fraction: Double) -> Point {
            let theta = fraction * turnDegrees * .pi / 180
            return center + simd_quatd(angle: theta, axis: normal).act(start - center)
        }
    }

    public struct Leg: Codable, Equatable, Sendable {
        public let fromStation, toStation: Int
        public let start, end: Point
        public let straightMM: Double
        public let bend: Bend?
    }

    /// Feed between tangent points. Roll is about the incoming direction
    /// from the preceding bend plane. The first bend establishes zero.
    public struct Feed: Codable, Equatable, Sendable {
        public let station: Int
        public let feedMM, rollDegrees, turnDegrees, radiusMM, developedMM: Double
    }
    public struct Layout: Codable, Equatable, Sendable {
        public let rows: [Feed]
        public let tailMM: Double
        public var csv: String {
            func n(_ v: Double) -> String { String(format:"%.6f",locale:Locale(identifier:"en_US_POSIX"),v) }
            var lines = ["Station,Feed mm,Roll deg,Bend deg,CLR mm,Developed mm"]
            for row in rows {
                let values = [row.feedMM,row.rollDegrees,row.turnDegrees,row.radiusMM,row.developedMM]
                lines.append(([String(row.station)] + values.map(n)).joined(separator:","))
            }
            lines.append("Tail,\(n(tailMM)),,,,\(n((rows.last?.developedMM ?? 0)+tailMM))")
            return lines.joined(separator:"\n") + "\n"
        }
    }

    public struct BendSchedule: Codable, Equatable, Sendable {
        public let legs: [Leg]
        public let lengthMM: Double

        /// Sharp turns have no defined tool radius. Do not issue misleading
        /// roll values or a partial layout when such a corner is present.
        public var layout: Layout? {
            var feed = 0.0, developed = 0.0
            var plane: Point?
            var rows = [Feed]()
            let closed = legs.last?.toStation == legs.first?.fromStation
            for (i,leg) in legs.enumerated() {
                let travel = simd_normalize(leg.end-leg.start)
                feed += leg.straightMM
                guard let bend = leg.bend else {
                    if i+1 < legs.count || closed {
                        let next = legs[(i+1)%legs.count]
                        guard simd_distance(travel,simd_normalize(next.end-next.start)) < 1e-7 else { return nil }
                    }
                    continue
                }
                let roll = plane.map { atan2(simd_dot(travel,simd_cross($0,bend.normal)),simd_dot($0,bend.normal)) } ?? 0
                developed += feed + bend.arcLengthMM
                rows.append(Feed(station:bend.station,feedMM:feed,rollDegrees:roll*180 / .pi,
                                 turnDegrees:bend.turnDegrees,radiusMM:bend.radiusMM,developedMM:developed))
                feed = 0
                plane = bend.normal
            }
            return Layout(rows:rows,tailMM:feed)
        }
    }

    /// Points are the theoretical sharp intersections. Trim both neighboring
    /// legs back to the tangent points of a true circular centerline arc.
    public func schedule() throws -> BendSchedule {
        try schedule(points: try solved())
    }

    func schedule(points p: [Point]) throws -> BendSchedule {
        guard !smooth else { throw SketchError.invalid("Use straight legs for a bend schedule.") }
        let n = p.count
        var bends = [Bend?](repeating: nil, count: n)
        for i in p.indices {
            guard let radius = stations[i].bendRadius else { continue }
            guard (closed || (i > 0 && i < n-1)), (0.001...100000).contains(radius) else {
                throw SketchError.invalid("Station \(i+1) needs a positive bend radius and two neighboring legs.")
            }
            let a = simd_normalize(p[i] - p[(i+n-1)%n]), b = simd_normalize(p[(i+1)%n] - p[i])
            let cross = simd_cross(a,b)
            let angle = atan2(simd_length(cross), simd_dot(a,b))
            guard angle > 1e-6, angle < .pi - 1e-6 else {
                throw SketchError.invalid("Station \(i+1) needs a turn between 0° and 180° for a bend.")
            }
            let setback = radius * tan(angle/2)
            let start = p[i] - setback*a, axis = simd_normalize(cross)
            bends[i] = Bend(station: i+1, radiusMM: radius, turnDegrees: angle*180 / .pi, arcLengthMM: angle*radius,
                            start: start, end: p[i] + setback*b, center: start + radius*simd_cross(axis,a), normal: axis)
        }
        var legs = [Leg](), total = 0.0
        for i in 0..<(closed ? n : n-1) {
            let j = (i+1)%n, start = bends[i]?.end ?? p[i], end = bends[j]?.start ?? p[j]
            let length = simd_dot(end-start,simd_normalize(p[j]-p[i]))
            guard length > 1e-6 else {
                throw SketchError.invalid("Bends consume leg \(i+1)–\(j+1). Reduce the radius or lengthen this leg.")
            }
            legs.append(Leg(fromStation:i+1, toStation:j+1, start:start, end:end, straightMM:length, bend:bends[j]))
            total += length + (bends[j]?.arcLengthMM ?? 0)
        }
        return BendSchedule(legs:legs, lengthMM:total)
    }

    public var hasBends: Bool { stations.contains { $0.bendRadius != nil } }

    /// References identify the station at the end of the driving chord.
    /// Keep that chord intact when inserting or removing other stations.
    public mutating func changeStation(at i: Int, inserting station: Station?) throws {
        let inserting = station != nil
        guard stations.indices.contains(i) || (i == stations.count && inserting),
              inserting ? stations.count < 64 : stations.count > (closed ? 3 : 2) else {
            throw SketchError.invalid("Check the station count.")
        }
        var changed = stations
        var remapped = constraints
        for (k, constraint) in (constraints ?? []).enumerated() {
            remapped?[k].stations = try constraint.stations.map { number in
                guard number > 0, number <= stations.count, inserting || number != i+1 else {
                    throw SketchError.invalid("Edit constraint \(k+1) (\(constraint.kind.rawValue)) before removing its station.")
                }
                return number > i ? number + (inserting ? 1 : -1) : number
            }
        }
        for j in stations.indices where inserting || i != j {
            func remap(_ number: Int) throws -> Int {
                if number < 1 || number > stations.count || (!inserting && number == i+1) {
                    throw SketchError.invalid("Station \(j+1) depends on this point. Unlink it before deleting the point.")
                }
                return number > i ? number + (inserting ? 1 : -1) : number
            }
            if var link = stations[j].link {
                link.source = try remap(link.source)
                link.pivot = try link.pivot.map(remap)
                changed[j].link = link
            }
            guard let end = stations[j].reference else { continue }
            guard end >= 2, end <= stations.count, end != i+1 && (inserting || end != i+2) else {
                throw SketchError.invalid("Station \(j+1) references this leg. Change its reference before splitting or deleting it.")
            }
            if end > i+1 { changed[j].reference = end + (inserting ? 1 : -1) }
        }
        if let station { changed.insert(station, at:i) }
        else {
            // The new anchor loses its incoming dimensions, so keep the position they produced.
            let anchor = i == 0 ? (try? solved())?[1] : nil
            changed.remove(at:i)
            if i == 0 { changed[0] = Station(anchor ?? changed[0].point, tangent:changed[0].tangent, bendRadius:changed[0].bendRadius) }
            if !closed {
                changed[0].bendRadius = nil
                changed[changed.count-1].bendRadius = nil
            }
        }
        stations = changed
        constraints = remapped
    }

    func hermiteTangents() throws -> [Point] {
        let pts = try solved()
        return try tangents(pts)
    }

    func tangents(_ pts:[Point]) throws -> [Point] {
        let n = pts.count
        func tangent(_ i: Int) -> Point {
            if let t = stations[i].tangent { return t }
            if !closed && i == 0 { return pts[1] - pts[0] }
            if !closed && i == n-1 { return pts[i] - pts[i-1] }
            let a = pts[i] - pts[(i+n-1)%n], b = pts[(i+1)%n] - pts[i]
            return (simd_normalize(a) + simd_normalize(b)) * (min(simd_length(a),simd_length(b))*0.5)
        }
        let values = pts.indices.map(tangent)
        guard values.allSatisfy({simd_length($0) > 1e-7}) else {
            throw SketchError.invalid("A smooth path cannot reverse at a station. Move the station or define its tangent.")
        }
        return values
    }

    /// Validate solvability and tangents/bends without allocating a sampled polyline.
    func validatePath() throws {
        _ = try validatePathPoints()
    }

    func validatePathPoints() throws -> [Point] {
        let pts = try solved()
        if !smooth {
            if hasBends { _ = try schedule(points: pts) }
        } else {
            _ = try tangents(pts)
        }
        return pts
    }

    /// Cubic Hermite interpolation with chord-length weighted tangent handles.
    public func samples(subdivisions: Int = 12) throws -> [Point] {
        try samples(subdivisions: subdivisions, solvedPoints: nil)
    }

    func samples(subdivisions: Int = 12, solvedPoints: [Point]?) throws -> [Point] {
        let pts = try solvedPoints ?? solved(), n = pts.count
        if !smooth {
            guard hasBends else { return closed ? pts + [pts[0]] : pts }
            let route = try schedule(points: pts)
            var path = [route.legs[0].start]
            for leg in route.legs {
                path.append(leg.end)
                if let bend = leg.bend {
                    let steps = max(2, Int(ceil(Double(min(64,max(1,subdivisions))) * bend.turnDegrees/90)))
                    for k in 1..<steps { path.append(bend.position(Double(k)/Double(steps))) }
                    path.append(bend.end)
                }
            }
            return path
        }
        let handles = try tangents(pts)
        let steps = max(1,min(64,subdivisions))
        var path = [pts[0]]
        path.reserveCapacity(1 + (closed ? n : n - 1) * steps)
        for i in 0..<(closed ? n : n-1) {
            let j = (i+1)%n, a = handles[i], b = handles[j]
            for k in 1...steps {
                let t = Double(k)/Double(steps), u = 1-t
                let endpoints = pts[i]*(u*u*(1+2*t)) + pts[j]*(t*t*(1+2*u))
                path.append(endpoints + (a*u - b*t)*(t*u))
            }
        }
        return path
    }
}

public enum SpatialFeature: Codable, Equatable, Sendable {
    case path(SpatialSketch)
    case surface(SurfaceDesign)
    case sculpt(SculptDesign)
    case loft(SpatialLoft)
    case member(FrameMember)
    case gusset(FrameGusset)
    case rolled(RolledSheet)

    public var title: String {
        switch self {
        case .member: "Frame Member"
        case .gusset: "Gusset Plate"
        case .rolled: "Rolled Sheet"
        case .path: "3D Sketch"
        case .surface: "Surface"
        case .sculpt: "Sculpt"
        case .loft(let design): design.profile == .sections ? "Spatial Loft" : "Spatial Sweep"
        }
    }
    /// Parameters repeat the feature IDs of their inputs, so a copy must update both.
    func remappingSources(_ map: (CADID) throws -> CADID) throws -> Self {
        switch self {
        case .path(var sketch):
            sketch.constraints = try sketch.constraints?.map { constraint in
                var copy = constraint
                if let source = constraint.pin?.source { copy.pin?.source = try map(source) }
                return copy
            }
            return .path(sketch)
        case .surface(var design):
            design.matches = try design.matches.map { match in
                var copy = match
                copy.featureID = try map(match.featureID)
                return copy
            }
            design.trimSource = try design.trimSource.map(map)
            design.sew = try design.sew?.map(map)
            return .surface(design)
        case .sculpt, .loft, .member, .gusset, .rolled:
            return self
        }
    }
    func validate(inputs: [FeatureInput]) throws {
        if case .loft(let p) = self {
            let ids = inputs.compactMap { input -> CADID? in
                if case .featureSource(let id) = input { return id }
                return nil
            }
            guard Set(ids).count == inputs.count else { throw SketchError.invalid("Choose distinct 3D sketches.") }
            return try p.validate(count:ids.count)
        }
        switch self {
        case .path(let sketch):
            guard inputs == sketch.pinSources.map(FeatureInput.featureSource) else {
                throw SketchError.invalid("3D sketch inputs must match the pinned sketches or surfaces in first-use order.")
            }
            try sketch.validatePath()
        case .sculpt(let design):
            try design.validate(inputs: inputs)
        case .surface(let design):
            guard inputs == design.surfaceSources.map(FeatureInput.featureSource) else { throw SketchError.invalid("Unexpected spatial input.") }
            try design.validate()
        case .rolled(let roll):
            guard inputs.count == 1, case .featureSource = inputs[0] else {
                throw SketchError.invalid("A rolled sheet needs a single axis sketch.")
            }
            try roll.validate()
        case .gusset(let g):
            guard inputs.count == 1, case .featureSource = inputs[0] else {
                throw SketchError.invalid("A gusset plate needs a single master 3D sketch.")
            }
            try g.validate()
        case .member(let m):
            guard inputs.count == 1, case .featureSource = inputs[0] else {
                throw SketchError.invalid("A frame member needs one master 3D sketch.")
            }
            try m.validate()
        case .loft: break
        }
    }
}

/// Jointly solve the XYZ coordinates. Legacy station constructions supply the
/// initial guess and exact equations, so linked points remain associative.
private struct SpatialSystem {
    typealias Point = SpatialSketch.Point
    typealias Constraint = SpatialSketch.Constraint

    struct Equation {
        let condition: Constraint
        let label: String
        let number: Int?
        let indices: [Int]
    }
    let sketch: SpatialSketch
    let seed: [Point]
    private var equations = [Equation]()
    private var columns: Int { seed.count * 3 }

    init(_ sketch: SpatialSketch) throws {
        self.sketch = sketch
        seed = try sketch.sequential()
        guard (sketch.constraints?.count ?? 0) <= 128 else {
            throw SketchError.invalid("Use at most 128 constraints per 3D sketch.")
        }
        for (i,s) in sketch.stations.enumerated() where i > 0 {
            let chord = [i,i+1], end = s.reference ?? i
            let pair = [end-1,end]+chord
            func add(_ kind: Constraint.Kind, _ ids:[Int], _ value: Double? = nil) {
                equations.append(Equation(condition:.init(kind,stations:ids,value:value),
                    label:"station \(i+1) \(kind.rawValue)",number:nil,indices:ids.map { $0-1 }))
            }
            switch s.relation ?? .free {
            case .free: break
            case .x: add(.deltaY,chord,0); add(.deltaZ,chord,0)
            case .y: add(.deltaX,chord,0); add(.deltaZ,chord,0)
            case .z: add(.deltaX,chord,0); add(.deltaY,chord,0)
            case .xy: add(.deltaZ,chord,0)
            case .xz: add(.deltaY,chord,0)
            case .yz: add(.deltaX,chord,0)
            case .parallel: add(.parallel,pair)
            case .perpendicular: add(.perpendicular,pair)
            case .angle: add(.angle,pair,s.angleDegrees)
            }
            if s.equalLength == true { add(.equalLength,pair) }
            if let length = s.length { add(.distance,chord,length) }
        }
        for (i,c) in (sketch.constraints ?? []).enumerated() {
            try c.validate(number:i+1,count:sketch.stations.count)
            let ids = c.stations, label = "#\(i+1) \(c.kind.rawValue)"
            equations.append(Equation(condition:c,label:label,number:i+1,indices:ids.map { $0-1 }))
        }
    }

    /// Sparse residual blocks. One vector per affected station holds the
    /// partial derivatives of a scalar residual with respect to its XYZ.
    struct Row {
        var value: Double
        var gradients: [(Int,Point)]
        var label: String
        var number: Int?
    }

    private func rows(_ p:[Point]) throws -> [Row] {
        var rows = [Row]()
        let axes: [Point] = [[1,0,0],[0,1,0],[0,0,1]]
        for (i,station) in sketch.stations.enumerated() {
            guard let link = station.link else { continue }
            let error = p[i] - station.point - (try link.origin(p))
            // Apply the transposed linear transform to each residual axis.
            for axis in axes {
                let component: Point
                switch link.kind {
                case .offset: component = axis
                case .between: component = axis * (1-link.fraction!)
                case .mirror:
                    let n = link.axis!.direction
                    component = axis - n * (2*simd_dot(n,axis))
                case .rotate:
                    component = simd_quatd(angle:-link.degrees! * .pi/180,axis:link.axis!.direction).act(axis)
                }
                var gradients = [(i,axis),(link.source-1,-component)]
                if let pivot = link.pivot { gradients.append((pivot-1,component-axis)) }
                rows.append(Row(value:simd_dot(error,axis),gradients:gradients,label:"station \(i+1) link",number:nil))
            }
        }
        for equation in equations {
            let c = equation.condition, ids = equation.indices, a = ids[0]
            let value = c.value ?? 0
            func add(_ error:Double, _ gradients:[(Int,Point)]) {
                rows.append(Row(value:error,gradients:gradients,label:equation.label,number:equation.number))
            }
            func direction(_ line:Point) throws -> Point {
                guard simd_length(line) > 1e-9 else {
                    throw SketchError.invalid("Undefined direction for \(equation.label). Separate coincident endpoints or spread the plane's three stations.")
                }
                return simd_normalize(line)
            }
            switch c.kind {
            case .fixed:
                let delta = p[a] - c.point!
                for axis in axes { add(simd_dot(delta,axis),[(a,axis)]) }
            case .fixX,.fixY,.fixZ:
                let axis = axes[c.kind == .fixX ? 0 : c.kind == .fixY ? 1 : 2]
                add(simd_dot(p[a],axis)-value,[(a,axis)])
            case .deltaX,.deltaY,.deltaZ:
                let axis = axes[c.kind == .deltaX ? 0 : c.kind == .deltaY ? 1 : 2]
                let b = ids[1]
                add(simd_dot(p[b]-p[a],axis)-value,[(a,-axis),(b,axis)])
            case .distance:
                let b = ids[1], d = p[b]-p[a]
                let n = simd_length(d) > 1e-9 ? simd_normalize(d) : axes[0]
                add(simd_length(d)-value,[(a,-n),(b,n)])
            case .coincident:
                let b = ids[1]
                for axis in axes { add(simd_dot(p[b]-p[a],axis),[(a,-axis),(b,axis)]) }
            case .midpoint:
                let b = ids[1], d = ids[2]
                let error = p[a] - (p[b]+p[d])*0.5
                for axis in axes { add(simd_dot(error,axis),[(a,axis),(b,-axis/2),(d,-axis/2)]) }
            case .pointOnLine:
                let b = ids[1], d = ids[2]
                let line = p[d]-p[b], u = try direction(line), v = p[a]-p[b]
                for axis in axes {
                    let ga = simd_cross(u,axis), normal = simd_cross(axis,v)
                    let gd = (normal-u*simd_dot(normal,u))/simd_length(line)
                    add(simd_dot(v,ga),[(a,ga),(b,-ga-gd),(d,gd)])
                }
            case .coplanar:
                let b = ids[1], d = ids[2], e = ids[3]
                let u = p[b]-p[a], v = p[d]-p[a], w = p[e]-p[a]
                let cross = simd_cross(u,v), n = try direction(cross), residual = simd_dot(w,n)
                let h = (w - n*residual)/simd_length(cross)
                let gb = simd_cross(v,h), gd = simd_cross(h,u)
                add(residual,[(e,n),(b,gb),(d,gd),(a,-n-gb-gd)])
            case .equalLength,.parallel,.perpendicular,.angle:
                let b = ids[1], d = ids[2], e = ids[3]
                let ab = p[b]-p[a], de = p[e]-p[d]
                let u = try direction(ab), v = try direction(de)
                let l = simd_length(ab), m = simd_length(de)
                func pair(_ residual:Double, _ g:Point, _ h:Point) {
                    add(residual,[(a,-g),(b,g),(d,-h),(e,h)])
                }
                if c.kind == .equalLength { pair(l-m,u,-v); continue }
                let cosine = simd_dot(u,v)
                let unit = max(1,min(simd_distance(seed[b],seed[a]),simd_distance(seed[e],seed[d])))
                if c.kind == .parallel {
                    let sign = cosine < 0 ? -1.0 : 1.0
                    for axis in axes {
                        let g = (axis-u*simd_dot(axis,u))/l
                        let h = (axis-v*simd_dot(axis,v))/m
                        pair(unit*simd_dot(u-sign*v,axis),g*unit,-sign*h*unit)
                    }
                } else {
                    let cross = simd_cross(u,v)
                    // At a straight starting pose there is no preferred plane.
                    // Pick a deterministic plane to begin opening the angle.
                    let side = abs(u.z) < 0.9 ? axes[2] : axes[1]
                    let n = simd_length(cross) > 1e-12 ? simd_normalize(cross) : simd_normalize(simd_cross(u,side))
                    let angle = c.kind == .angle ? value * .pi/180 : .pi/2
                    pair(unit*(atan2(simd_length(cross),cosine)-angle),simd_cross(u,n)*(unit/l),simd_cross(n,v)*(unit/m))
                }
            }
        }
        return rows
    }

    private func matrix(_ rows:[Row]) -> [Double] {
        var matrix = [Double](repeating:0,count:rows.count * columns)
        for (i,row) in rows.enumerated() {
            for (j,v) in row.gradients {
                for k in 0..<3 { matrix[(3*j+k)*rows.count+i] += v[k] }
            }
        }
        return matrix
    }

    /// On long chains the Jacobian is much wider than it is tall. During
    /// pointer motion compute the damped minimum-norm step in the smaller
    /// equation space. Tight corrections and rank still use the SVD.
    private func dragStep(_ rows:[Row], damping:Double) -> [Double]? {
        let m = rows.count
        guard columns >= 36, m <= columns else { return nil }
        let transpose = matrix(rows)
        var a = [Double](repeating:0,count:m*columns)
        var gram = [Double](repeating:0,count:m*m)
        let n = vDSP_Length(columns), r = vDSP_Length(m)
        vDSP_mtransD(transpose,1,&a,1,r,n)
        vDSP_mmulD(a,1,transpose,1,&gram,1,r,r,n)
        for i in 0..<m { gram[i*(m+1)] += max(1e-10,damping) }
        var y = rows.map { -$0.value }
        // Positive definite by construction. Fall back to SVD on loss of
        // definiteness rather than passing an invalid step to the model.
        let factored = gram.withUnsafeMutableBufferPointer { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            for i in 0..<m {
                let pivot = base + i*m
                guard pivot[i] > 0 else { return false }
                var inverse = 1/sqrt(pivot[i])
                let length = vDSP_Length(m-i)
                vDSP_vsmulD(pivot+i,1,&inverse,pivot+i,1,length)
                y[i] *= inverse
                for j in (i+1)..<m {
                    let row = base + j*m
                    var multiplier = -pivot[j]
                    vDSP_vsmaD(pivot+j,1,&multiplier,row+j,1,row+j,1,vDSP_Length(m-j))
                    y[j] += multiplier*y[i]
                }
            }
            return true
        }
        guard factored else { return nil }
        for i in (0..<m).reversed() {
            for j in (i+1)..<m { y[i] -= gram[i*m+j]*y[j] }
            y[i] /= gram[i*m+i]
        }
        var delta = [Double](repeating:0,count:columns)
        vDSP_mmulD(transpose,1,y,1,&delta,1,n,1,r)
        return delta
    }

    private func factor(_ rows:[Row]) throws -> SketchFactorization {
        guard let factor = SketchFactorization(rows:rows.count,columns:columns,matrix:matrix(rows)) else {
            throw SketchError.invalid("The 3D constraints are ill-conditioned. Check lengths and directions.")
        }
        return factor
    }

    private func residual(_ points:[Point], drag:(Int,Point)?, weight:Double) throws -> [Row] {
        var result = try rows(points)
        if let (station,target) = drag {
            let delta = points[station]-target
            for axis in 0..<3 {
                var gradient = Point.zero
                gradient[axis] = weight
                result.append(Row(value:delta[axis]*weight,gradients:[(station,gradient)],label:"drag",number:nil))
            }
        }
        return result
    }

    private func norm(_ rows:[Row]) -> Double { rows.reduce(0) { $0 + $1.value*$1.value } }

    /// For a simple chain with a locked base, initialize an end drag with
    /// forward/backward length projection. This avoids folding a long route
    /// through itself in one large Newton step. The joint solve still checks
    /// the result and handles extra locks or angular constraints separately.
    private func chainSeed(_ drag:(Int,Point)) -> [Point]? {
        guard drag.0 == seed.count-1, let rules = sketch.constraints, rules.count == 1,
              rules[0].kind == .fixed, rules[0].stations == [1], let base = rules[0].point,
              sketch.stations.dropFirst().allSatisfy({ $0.length != nil && ($0.relation ?? .free) == .free }) else {
            return nil
        }
        let lengths = sketch.stations.dropFirst().compactMap(\.length)
        var positions = seed
        if simd_distance(base,drag.1) >= lengths.reduce(0,+) {
            let axis = simd_normalize(drag.1-base)
            positions[0] = base
            for i in lengths.indices { positions[i+1] = positions[i] + axis*lengths[i] }
            return positions
        }
        for _ in 0..<48 {
            positions[drag.0] = drag.1
            for i in lengths.indices.reversed() {
                let d = positions[i]-positions[i+1]
                guard simd_length(d) > 1e-9 else { return nil }
                positions[i] = positions[i+1] + simd_normalize(d)*lengths[i]
            }
            positions[0] = base
            for i in lengths.indices {
                let d = positions[i+1]-positions[i]
                guard simd_length(d) > 1e-9 else { return nil }
                positions[i+1] = positions[i] + simd_normalize(d)*lengths[i]
            }
            if simd_distance(positions[drag.0],drag.1) < 1e-9 { break }
        }
        return positions
    }

    /// Levenberg–Marquardt with a minimum-norm SVD step. A drag first
    /// biases free coordinates toward the pointer. A final hard solve
    /// projects them back onto the exact geometric constraints.
    func fit(drag:(Int,Point)? = nil) throws -> (points:[Point], iterations:Int, rows:[Row]) {
        var p = drag.flatMap(chainSeed) ?? seed
        var iterations = 0
        // A strong weight can reach across curved DOFs, then a light
        // objective reduces drift from fixed anchors before exact projection.
        for weight in (drag == nil ? [0.0] : [4.0,0.005,0.0]) {
            let objective = weight == 0 ? nil : drag
            var current = try residual(p,drag:objective,weight:weight)
            var damping = 1e-8
            var previous: SketchFactorization?
            for _ in 0..<(objective == nil ? 60 : 32) {
                if current.allSatisfy({ abs($0.value) < 1e-9 }) { break }
                let delta: [Double]
                if objective != nil || damping >= 1e-10, let fast = dragStep(current,damping:damping) {
                    delta = fast
                } else {
                    let decomposition = try previous ?? factor(current)
                    previous = decomposition
                    delta = decomposition.step(current.map(\.value),damping:damping)
                }
                if delta.allSatisfy({ abs($0) < 1e-12 }) { break }
                let candidate = p.indices.map { i in
                    p[i] + Point(delta[3*i],delta[3*i+1],delta[3*i+2])
                }
                iterations += 1
                if candidate.allSatisfy({simd_length($0)<1e6}),
                   let trial = try? residual(candidate,drag:objective,weight:weight), norm(trial) < norm(current) {
                    p = candidate
                    current = trial
                    previous = nil
                    damping = max(1e-14,damping*0.2)
                } else {
                    damping *= 10
                    if damping > 1e8 { break }
                }
            }
            if objective != nil { continue }
            let issues = current.filter { abs($0.value) >= 1e-8 }.sorted { abs($0.value) > abs($1.value) }
            if !issues.isEmpty {
                var seen = Set<String>()
                let names = issues.map(\.label).filter { seen.insert($0).inserted }.prefix(4)
                throw SketchError.invalid("3D constraints could not be satisfied together. Check \(names.joined(separator:", ")). Adjust a target or the starting pose.")
            }
            for i in p.indices where i > 0 || sketch.closed {
                let before = i == 0 ? p.count-1 : i-1
                if simd_distance(p[i],p[before]) <= 1e-6 {
                    throw SketchError.invalid("Constraints collapse leg \(before+1)–\(i+1). Keep adjacent stations apart.")
                }
            }
            return (p,iterations,current)
        }
        throw SketchError.invalid("Could not solve the sketch.")
    }

    func solution() throws -> SpatialSketch.Solution {
        let result = try fit()
        let rows = result.rows
        let f = try factor(rows)
        let rank = f.rank
        let stride = f.singular.count
        // The diagonal 3×3 blocks of I−VᵣVᵣᵀ give the local nullspace
        // projection. A station can move even when every coordinate appears
        // in the equations. Its mobility is the rank of this small block.
        let mobility = rank == columns ? [Int](repeating:0,count:seed.count) : seed.indices.map { i -> Int in
            var block = matrix_identity_double3x3
            for j in 0..<rank {
                let index = 3*i*stride+j
                let axis = Point(f.right[index],f.right[index+stride],f.right[index+2*stride])
                for k in 0..<3 { block[k] -= axis*axis[k] }
            }
            var basis = [Point]()
            for k in 0..<3 {
                var v = block[k]
                for unit in basis { v -= unit*simd_dot(unit,v) }
                if simd_length(v) > 1e-8 { basis.append(simd_normalize(v)) }
            }
            return basis.count
        }
        // Incremental rank in the left singular subspace identifies whole
        // redundant constraints without counting intrinsic dependencies
        // (parallelism uses three coordinates but removes two freedoms).
        let redundant = rows.count == rank ? [] : dependentRules(rows,f,rank:rank)
        return .init(points:result.points,degreesOfFreedom:columns-rank,rank:rank,redundant:redundant,
                     mobility:mobility,iterations:result.iterations,maxResidual:rows.map {abs($0.value)}.max() ?? 0)
    }

    private func dependentRules(_ rows:[Row], _ f:SketchFactorization, rank:Int) -> [Int] {
        var active = Set<Int>()
        var count = 0
        // Avoid a separate factorization per constraint. Orthogonalize only
        // its projection in the numerical row space, in authored order.
        var storage = [Double](repeating:0,count:(rank+1)*rank)
        storage.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress, rank > 0 else { return }
            let length = vDSP_Length(rank)
            for (i,row) in rows.enumerated() {
                if count == rank { break }
                let v = base + count*rank
                for k in 0..<rank { v[k] = f.left[k*rows.count+i] }
                for j in 0..<count {
                    let unit = base + j*rank
                    var projection = 0.0
                    vDSP_dotprD(unit,1,v,1,&projection,length)
                    projection = -projection
                    vDSP_vsmaD(unit,1,&projection,v,1,v,1,length)
                }
                var norm = 0.0
                vDSP_dotprD(v,1,v,1,&norm,length)
                if norm > 1e-16 {
                    var scale = 1/sqrt(norm)
                    vDSP_vsmulD(v,1,&scale,v,1,length)
                    count += 1
                    if let number = row.number { active.insert(number) }
                }
            }
        }
        return (sketch.constraints ?? []).indices.map { $0+1 }.filter { !active.contains($0) }
    }
}
