import Foundation
import MacCadGeometry
import MacCadSketch
import simd

public struct SpatialLoft: Equatable, Codable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Profile: String, CaseIterable, Codable, Sendable { case circle, rectangle, polygon, sections }
    public var profile: Profile
    public var width: Double
    public var height: Double
    public var endScale: Double
    public var twist: Double
    public var up: Point?
    public var polygon: [SIMD2<Double>]?
    public var wall: Double
    public var ruled: Bool
    public var railCount: Int

    public init(profile: Profile = .circle, width: Double = 8, height: Double = 4, endScale: Double = 1,
                twist: Double = 0, up: Point? = nil, polygon: [SIMD2<Double>]? = nil,
                wall: Double = 0, ruled: Bool = false, railCount: Int = 0) {
        self.profile = profile; self.width = width; self.height = height; self.endScale = endScale
        self.twist = twist; self.up = up; self.polygon = polygon; self.wall = wall; self.ruled = ruled
        self.railCount = railCount
    }

    func validate(count: Int) throws {
        guard (0...2).contains(railCount), profile == .sections ? (2...12).contains(count-railCount) : count == 1 && railCount == 0,
              width > 0.001, height > 0.001, width <= 1e5, height <= 1e5, (0.01...100).contains(endScale),
              abs(twist) <= 720, wall >= 0, wall == 0 || (profile == .circle && 2*wall < width*min(1,endScale)-0.001) else {
            throw SketchError.invalid("Check the sources, dimensions, twist (±720°) and wall at the narrow end.")
        }
        if profile == .circle, twist != 0 {
            throw SketchError.invalid("Twist requires a rectangular or polygonal profile.")
        }
        if profile == .sections {
            guard twist == 0, endScale == 1, up == nil, !ruled || railCount == 0 else {
                throw SketchError.invalid("Orient and scale lofts in their source sketches. Guided lofts require a smooth connection.")
            }
        }
        if profile == .polygon {
            guard let polygon, (3...64).contains(polygon.count), polygon.allSatisfy({simd_length($0)<1e5}) else {
                throw SketchError.invalid("Enter 3–64 profile vertices without duplicating the first.")
            }
            _ = try Curve.checkedPolygonArea(polygon)
        } else if polygon != nil { throw SketchError.invalid("Select Polygon to supply vertices.") }
    }

    public func sections(_ paths: [SpatialSketch]) throws -> [[Point]] {
        try validate(count:paths.count)
        if profile == .sections { return try skin(paths) }
        let path = paths[0]
        guard !path.closed else { throw SketchError.invalid("Choose an open 3D path for the spine.") }
        // Sample cubic spans even on long routes. A midpoint alone misses
        // the two lobes of an S curve with matching endpoint tangents.
        let spans = max(1, path.stations.count - 1)
        let samples = try path.samples(subdivisions: max(3, min(6, 108 / spans)))
        let chords = zip(samples, samples.dropFirst()).map { simd_distance($0, $1) }
        guard chords.allSatisfy({ $0 > 1e-6 }) else { throw SketchError.invalid("A path segment collapses.") }
        let total = chords.reduce(0, +)
        // Rotation is by travelled distance, so subdivide individual long
        // chords. A global station count can otherwise hide whole turns.
        var centers = [samples[0]], lengths = [Double]()
        for (i, chord) in chords.enumerated() {
            let steps = max(1, Int(ceil(abs(twist) * chord / total / 24)))
            for j in 1...steps {
                let delta = samples[i+1] - samples[i]
                centers.append(samples[i] + delta * (Double(j) / Double(steps)))
                lengths.append(chord / Double(steps))
            }
        }
        var distance = 0.0, result = [[Point]]()
        var previous: Point?, axis = Point.zero
        let hw = width/2, hh = height/2
        let profile2D = polygon ?? [[-hw,-hh],[hw,-hh],[hw,hh],[-hw,hh]]
        for i in centers.indices {
            let origin = centers[i]
            let before = i == 0 ? Point.zero : simd_normalize(origin-centers[i-1])
            let after = i == centers.count-1 ? Point.zero : simd_normalize(centers[i+1]-origin)
            guard simd_length(before+after)>1e-6 else { throw SketchError.invalid("The spine doubles back at a station.") }
            let tangent = simd_normalize(before+after)
            if let previous {
                distance += lengths[i-1]
                axis = simd_quatd(from:previous,to:tangent).act(axis)
            } else {
                axis = up ?? (abs(tangent.z)<0.95 ? [0,0,1] : [1,0,0])
            }
            axis -= tangent*simd_dot(axis,tangent)
            guard simd_length(axis)>1e-7 else { throw SketchError.invalid("Choose a start axis transverse to the path.") }
            axis = simd_normalize(axis)
            let t=distance/total, size=1+(endScale-1)*t
            let x=simd_quatd(angle:twist * .pi / 180 * t,axis:tangent).act(axis)*size
            let y=simd_cross(tangent,x)
            if profile == .circle {
                result.append([origin,origin+x*hw,origin+y*hw])
            } else {
                result.append(profile2D.map { origin + x * $0.x + y * $0.y })
            }
            previous=tangent
        }
        return result
    }

    private func skin(_ paths:[SpatialSketch]) throws -> [[Point]] {
        let loops = paths.dropLast(railCount)
        var previousNormal: Point?
        let profiles = try loops.map { path -> [Point] in
            guard path.closed, !path.smooth else { throw SketchError.invalid("Use closed linear 3D sketches for the sections.") }
            let pts = try path.solved()
            let axis = pts[1]-pts[0]
            guard let normal = pts.dropFirst(2).map({simd_cross(axis,$0-pts[0])}).first(where:{simd_length($0)>1e-7}),
                  pts.allSatisfy({abs(simd_dot(simd_normalize(normal),$0-pts[0])) < 1e-6}) else {
                throw SketchError.invalid("Each section must enclose area in its own plane.")
            }
            let x = simd_normalize(axis), z = simd_normalize(normal), y = simd_cross(z, x)
            let flat = pts.map { SIMD2(simd_dot($0-pts[0], x), simd_dot($0-pts[0], y)) }
            let area = try Curve.checkedPolygonArea(flat)
            let oriented = area > 0 ? z : -z
            if let previousNormal, simd_dot(oriented, previousNormal) < -1e-8 {
                throw SketchError.invalid("Reverse the section winding or add an intermediate section.")
            }
            previousNormal = oriented
            return pts
        }
        guard profiles.allSatisfy({$0.count == profiles[0].count}) else {
            throw SketchError.invalid("Use matching section vertex counts and consistent winding.")
        }
        if railCount==0 { return profiles }
        let steps=6
        var anchors=[Int](), guides=[[Point]]()
        for rail in paths.suffix(railCount) {
            let knots=try rail.solved()
            guard rail.smooth, !rail.closed, knots.count==profiles.count,
                  let j=profiles[0].firstIndex(where:{simd_distance($0,knots[0])<1e-5}), !anchors.contains(j),
                  profiles.indices.allSatisfy({simd_distance(profiles[$0][j],knots[$0])<1e-5}) else {
                throw SketchError.invalid("Each smooth rail needs a station on the same distinct corner of every section.")
            }
            anchors.append(j);guides.append(try rail.samples(subdivisions:steps))
        }
        // Interpolate rail offsets across the section, preserving both rail
        // contacts exactly at sampled stations and every original profile.
        var rings = [[Point]]()
        for k in 0..<(profiles.count-1) {
            let a=profiles[k],b=profiles[k+1]
            for i in 0..<steps {
                let t=Double(i)/Double(steps)
                var ring = a.indices.map { a[$0]+(b[$0]-a[$0])*t }
                let deltas=anchors.indices.map { guides[$0][k*steps+i]-ring[anchors[$0]] }
                let p=ring[anchors[0]],d=ring[anchors.last!]-p
                if railCount==2 && simd_length(d)<1e-6 { throw SketchError.invalid("The two rail anchors cross.") }
                for j in ring.indices {
                    let f=railCount == 1 ? 0 : simd_dot(ring[j]-p,d)/simd_length_squared(d)
                    ring[j] += deltas[0] + (deltas.last!-deltas[0])*f
                }
                rings.append(ring)
            }
        }
        return rings + [profiles.last!]
    }
}

extension GeometryService {
    func spatialLoft(_ p:SpatialLoft, paths:[SpatialSketch], id:CADID) async throws -> Solid {
        let rings=try p.sections(paths)
        let points=rings.flatMap { $0 }
        return try await runSolid { result in
            points.map { MCGPoint(x:$0.x,y:$0.y,z:$0.z) }.withUnsafeBufferPointer { buffer in
                id.description.withCString { seed in
                    mcg_spatial_loft(buffer.baseAddress,rings.count,rings[0].count,p.profile == .circle ? 1:0,
                                     p.wall,p.ruled ? 1:0,seed,result)
                }
            }
        }
    }
}
