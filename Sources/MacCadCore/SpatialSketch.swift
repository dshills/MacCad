import Foundation
import MacCadSketch
import simd

/// A chain of dimensioned stations in component coordinates. Relations act on
/// the incoming chord. Each station depends only on earlier solved stations.
public struct SpatialSketch: Codable, Sendable, Equatable {
    public typealias Point = SIMD3<Double>
    public enum Relation: String, CaseIterable, Codable, Sendable {
        case free, x, y, z, xy, xz, yz, parallel, perpendicular
    }
    public struct Station: Codable, Equatable, Sendable {
        public var point: Point
        public var relation: Relation?
        public var length: Double?
        public var tangent: Point?
        public init(_ p: Point, relation: Relation? = nil, length: Double? = nil, tangent: Point? = nil) {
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
                case .parallel, .perpendicular:
                    guard i >= 2 else { throw SketchError.invalid("Station \(i+1) needs an earlier segment for this relation.") }
                    let u = simd_normalize(last - result[i-2])
                    let projection = simd_dot(d,u) * u
                    d = station.relation == .parallel ? projection : d - projection
                }
                guard simd_length(d) > 1e-6 else { throw SketchError.invalid("The constraints collapse segment \(i). Move its endpoint.") }
                if let l = station.length {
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

    /// Cubic Hermite interpolation with chord-length weighted tangent handles.
    public func samples(subdivisions: Int = 12) throws -> [Point] {
        let pts = try solved(), n = pts.count
        guard smooth else { return closed ? pts + [pts[0]] : pts }
        func tangent(_ i: Int) -> Point {
            if let t = stations[i].tangent { return t }
            if !closed && i == 0 { return pts[1] - pts[0] }
            if !closed && i == n-1 { return pts[i] - pts[i-1] }
            let a = pts[i] - pts[(i+n-1)%n], b = pts[(i+1)%n] - pts[i]
            return (simd_normalize(a) + simd_normalize(b)) * (min(simd_length(a),simd_length(b))*0.5)
        }
        let steps = max(1,min(64,subdivisions))
        var path = [pts[0]]
        for i in 0..<(closed ? n : n-1) {
            let j = (i+1)%n, a = tangent(i), b = tangent(j)
            guard min(simd_length(a),simd_length(b)) > 1e-7 else {
                throw SketchError.invalid("A smooth path cannot reverse at a station. Move the station or define its tangent.")
            }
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
