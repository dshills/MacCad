import Foundation
import MacCadSketch
import simd

/// A chain of dimensioned stations in component coordinates. Relations act on
/// the incoming chord. Each station depends only on earlier solved stations.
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
        public var kind: Kind
        public var source: Int
        public var pivot: Int?
        public var axis: Axis?
        public var degrees: Double?
        public var fraction: Double?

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
        public var link: Link?
        public var point: Point
        public var relation: Relation?
        public var length: Double?
        public var tangent: Point?
        public var bendRadius: Double?
        public var reference: Int?
        public var equalLength: Bool?
        public var angleDegrees: Double?
        public init(_ p: Point, relation: Relation? = nil, length: Double? = nil, tangent: Point? = nil,
                    bendRadius: Double? = nil, reference: Int? = nil, equalLength: Bool? = nil, angleDegrees: Double? = nil,
                    link: Link? = nil) {
            self.link = link
            self.bendRadius = bendRadius; self.reference = reference
            self.equalLength = equalLength; self.angleDegrees = angleDegrees
            point = p; self.relation = relation; self.length = length; self.tangent = tangent
        }
    }
    public var stations: [Station]
    public var smooth: Bool
    public var closed: Bool

    public init(_ stations: [Station], smooth: Bool = true, closed: Bool = false) {
        self.stations = stations; self.smooth = smooth; self.closed = closed
    }

    public func solved() throws -> [Point] {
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
        guard !smooth else { throw SketchError.invalid("Use straight legs for a bend schedule.") }
        let p = try solved(), n = p.count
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
        for j in stations.indices where inserting || i != j {
            func remap(_ number: Int) throws -> Int {
                if !inserting && number == i+1 {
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
            guard end != i+1 && (inserting || end != i+2) else {
                throw SketchError.invalid("Station \(j+1) references this leg. Change its reference before splitting or deleting it.")
            }
            if end > i+1 { changed[j].reference = end + (inserting ? 1 : -1) }
        }
        if let station { changed.insert(station, at:i) }
        else {
            changed.remove(at:i)
            if i == 0 { changed[0] = Station(changed[0].point, tangent:changed[0].tangent, bendRadius:changed[0].bendRadius) }
            if !closed {
                changed[0].bendRadius = nil
                changed[changed.count-1].bendRadius = nil
            }
        }
        stations = changed
    }

    func hermiteTangents() throws -> [Point] {
        let pts = try solved()
        return try tangents(pts)
    }

    private func tangents(_ pts:[Point]) throws -> [Point] {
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

    /// Cubic Hermite interpolation with chord-length weighted tangent handles.
    public func samples(subdivisions: Int = 12) throws -> [Point] {
        let pts = try solved(), n = pts.count
        if !smooth {
            guard hasBends else { return closed ? pts + [pts[0]] : pts }
            let route = try schedule()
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
    case loft(SpatialLoft)

    public var title: String {
        switch self {
        case .path: "3D Sketch"
        case .surface: "Surface"
        case .loft(let design): design.profile == .sections ? "Spatial Loft" : "Spatial Sweep"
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
        guard inputs.isEmpty else { throw SketchError.invalid("Unexpected spatial input.") }
        switch self {
        case .path(let sketch): _ = try sketch.samples()
        case .surface(let design): try design.validate()
        case .loft: break
        }
    }
}
