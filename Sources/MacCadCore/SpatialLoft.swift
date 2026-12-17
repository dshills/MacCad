import Foundation
import MacCadGeometry
import MacCadSketch
import simd

public struct SpatialLoft: Equatable, Codable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Profile: String, CaseIterable, Codable, Sendable { case circle, pipe, ellipse, rectangle, polygon, sketch, sections }
    public var profile: Profile
    public struct Control: Equatable, Codable, Sendable {
        public var fraction, scale, twistDegrees: Double
        public init(fraction: Double, scale: Double, twistDegrees: Double = 0) {
            self.fraction = fraction
            self.scale = scale
            self.twistDegrees = twistDegrees
        }
    }

    public var controls: [Control]?
    public var fixedUp: Bool?
    public var matchCorners: Bool?

    private var keys: [Control] {
        [Control(fraction:0, scale:1)] + (controls ?? []) + [Control(fraction:1, scale:endScale, twistDegrees:twist)]
    }

    private func validateControls() throws {
        guard (controls?.count ?? 0) <= 12 else { throw SketchError.invalid("Use up to 12 intermediate sweep stations.") }
        guard fixedUp != true || up != nil else { throw SketchError.invalid("Set a start axis to hold it along the path.") }
        guard profile == .sections || matchCorners != true else { throw SketchError.invalid("Corner matching is for lofts.") }
        if profile == .pipe || profile == .sections {
            guard controls?.isEmpty != false, fixedUp != true else {
                throw SketchError.invalid("Intermediate scale and twist require a variable sweep.")
            }
        }
        let track = keys
        var rotation = 0.0
        for (a,b) in zip(track,track.dropFirst()) {
            guard b.fraction-a.fraction >= 0.0001, (0.01...100).contains(b.scale), abs(b.twistDegrees) <= 720,
                  profile != .circle || b.twistDegrees == 0 else {
                throw SketchError.invalid("Use increasing interior fractions, scale 0.01–100 and twist within ±720° on non-round profiles.")
            }
            rotation += abs(b.twistDegrees-a.twistDegrees)
        }
        guard rotation <= 1440 else { throw SketchError.invalid("Reduce the cumulative twist below four revolutions.") }
    }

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
                wall: Double = 0, ruled: Bool = false, railCount: Int = 0,
                controls: [Control]? = nil, fixedUp: Bool? = nil, matchCorners: Bool? = nil) {
        self.profile = profile; self.width = width; self.height = height; self.endScale = endScale
        self.twist = twist; self.up = up; self.polygon = polygon; self.wall = wall; self.ruled = ruled
        self.railCount = railCount
        self.controls = controls; self.fixedUp = fixedUp; self.matchCorners = matchCorners
    }

    func validate(count: Int) throws {
        try validateControls()
        let minimumScale = keys.map(\.scale).min() ?? 1
        let minimumWidth = profile == .rectangle ? min(width,height) : width
        let validWall = wall == 0 || ([.circle,.pipe,.rectangle].contains(profile) && wall > 0 &&
                                       2*wall < minimumWidth*minimumScale-0.001)
        guard (0...8).contains(railCount) else { throw SketchError.invalid("Use up to eight rails.") }
        let validCount = profile == .sections ? (2...12).contains(count-railCount)
                                               : count == (profile == .sketch ? 2 : 1) && railCount == 0
        guard validCount,
              width > 0.001, height > 0.001, width <= 1e5, height <= 1e5, validWall else {
            throw SketchError.invalid("Check the sources, dimensions and wall at the narrowest section.")
        }
        if profile == .ellipse && width <= height {
            throw SketchError.invalid("Use a major width larger than the minor height. Use Circle for equal diameters.")
        }
        if let up, !simd_length(up).isFinite || simd_length(up) < 1e-7 {
            throw SketchError.invalid("Choose a finite, nonzero start axis.")
        }
        if profile == .pipe, endScale != 1 || twist != 0 || up != nil || ruled {
            throw SketchError.invalid("A routed pipe uses a constant round section normal to its path.")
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
        guard profile != .pipe else { throw SketchError.invalid("A pipe follows the bend schedule directly.") }
        let path = paths[0]
        guard !path.closed, !path.hasBends else { throw SketchError.invalid("For a closed or radiused route, select Pipe.") }
        // Sample cubic spans even on long routes. A midpoint alone misses
        // the two lobes of an S curve with matching endpoint tangents.
        let spans = max(1, path.stations.count - 1)
        let samples = try path.samples(subdivisions: max(3, min(6, 108 / spans)))
        let chords = zip(samples, samples.dropFirst()).map { simd_distance($0, $1) }
        guard chords.allSatisfy({ $0 > 1e-6 }) else { throw SketchError.invalid("A path segment collapses.") }
        let total = chords.reduce(0, +)
        // Merge exact control locations with sampled path vertices. Resolve
        // each interval separately so even reversing twists keep their peaks.
        let track = keys
        var centers = [samples[0]], scales = [1.0], angles = [0.0]
        var distance = 0.0, key = 1
        for (i, chord) in chords.enumerated() {
            let f0 = distance/total
            distance += chord
            let f1 = distance/total
            var cursor = f0
            while cursor < f1 {
                let a = track[key-1], b = track[key]
                let stop = min(b.fraction,f1)
                let t = (stop-a.fraction)/(b.fraction-a.fraction)
                let target = a.twistDegrees + t*(b.twistDegrees-a.twistDegrees)
                let steps = max(1,Int(ceil(abs(target-angles.last!)/24)))
                for j in 1...steps {
                    let fraction = cursor + (stop-cursor)*Double(j)/Double(steps)
                    let u = (fraction-a.fraction)/(b.fraction-a.fraction)
                    let center = samples[i] + (samples[i+1]-samples[i])*((fraction-f0)/(f1-f0))
                    if simd_distance(centers.last!,center) <= 1e-7 { continue }
                    centers.append(center)
                    scales.append(a.scale + u*(b.scale-a.scale))
                    angles.append(a.twistDegrees + u*(b.twistDegrees-a.twistDegrees))
                }
                if stop == b.fraction && key+1 < track.count { key += 1 }
                cursor = stop
            }
        }
        guard centers.count <= 280 else { throw SketchError.invalid("Reduce path stations or the total angle of twist.") }
        var result = [[Point]]()
        var previous: Point?, axis = Point.zero
        let hw = width/2, hh = height/2
        var profile2D = polygon ?? [[-hw,-hh],[hw,-hh],[hw,hh],[-hw,hh]]
        if profile == .sketch {
            let local = try Self.planarSection(paths[1])
            let center = local.points.reduce(.zero,+)/Double(local.points.count)
            profile2D = local.points.map { $0-center }
        }
        for i in centers.indices {
            let origin = centers[i]
            let before = i == 0 ? Point.zero : simd_normalize(origin-centers[i-1])
            let after = i == centers.count-1 ? Point.zero : simd_normalize(centers[i+1]-origin)
            guard simd_length(before+after)>1e-6 else { throw SketchError.invalid("The spine doubles back at a station.") }
            let tangent = simd_normalize(before+after)
            if let previous, fixedUp != true {
                axis = simd_quatd(from:previous,to:tangent).act(axis)
            } else {
                axis = up ?? (abs(tangent.z)<0.95 ? [0,0,1] : [1,0,0])
            }
            let reference = simd_normalize(axis)
            axis = reference - tangent*simd_dot(reference,tangent)
            guard simd_length(axis)>1e-7 else { throw SketchError.invalid("Choose an axis transverse to the path. A held axis must stay transverse along the route.") }
            axis = simd_normalize(axis)
            let x=simd_quatd(angle:angles[i] * .pi / 180, axis:tangent).act(axis)*scales[i]
            let y=simd_cross(tangent,x)
            if profile == .circle || profile == .ellipse {
                result.append([origin,origin+x*hw,origin+y*(profile == .ellipse ? hh : hw)])
            } else {
                result.append(profile2D.map { origin + x * $0.x + y * $0.y })
            }
            previous=tangent
        }
        return result
    }

    /// Align seams by minimizing travel in centered coordinates. When the
    /// section counts differ, retain all original corners with a common set
    /// of perimeter parameters (split edges, never cut across a corner).
    private func aligned(_ input: [[Point]]) throws -> [[Point]] {
        let counts = Set(input.map(\.count))
        guard matchCorners == true else {
            guard counts.count == 1 else { throw SketchError.invalid("Use matching vertex counts or enable Match corners.") }
            return input
        }
        guard railCount == 0 else { throw SketchError.invalid("Guides define correspondence. Turn off Match corners.") }
        func centroid(_ pts: [Point]) -> Point { pts.reduce(.zero,+)/Double(pts.count) }
        func at(_ pts:[Point], _ t: Double) -> Point {
            let k = t * Double(pts.count)
            let j = Int(k) % pts.count
            return pts[j] + (pts[(j+1)%pts.count]-pts[j])*(k-floor(k))
        }
        let fractions = Set(counts.flatMap { n in (0..<n).map { Double($0)/Double(n) } }).sorted()
        guard fractions.count <= 64 else { throw SketchError.invalid("Matching would produce more than 64 edges per section.") }
        var result = [fractions.map { at(input[0],$0) }]
        for pts in input.dropFirst() {
            let last = result.last!, center = centroid(last)
            var best = [Point](), minScore = Double.infinity
            for i in pts.indices {
                let rotated = Array(pts[i...]) + Array(pts[..<i])
                let candidate = fractions.map { at(rotated,$0) }
                let offset = center - centroid(candidate)
                var score = 0.0
                for j in last.indices { score += simd_length_squared(last[j] - candidate[j] - offset) }
                if score < minScore { minScore = score; best = candidate }
            }
            result.append(best)
        }
        return result
    }

    private static func planarSection(_ path: SpatialSketch) throws -> (vertices:[Point], points:[SIMD2<Double>], normal:Point) {
        guard path.closed, !path.smooth, !path.hasBends else {
            throw SketchError.invalid("Use closed straight-sided sketches for the sections.")
        }
        let pts = try path.solved()
        let axis = pts[1]-pts[0]
        guard let normal = pts.dropFirst(2).map({simd_cross(axis,$0-pts[0])}).first(where:{simd_length($0)>1e-7}),
              pts.allSatisfy({abs(simd_dot(simd_normalize(normal),$0-pts[0])) < 1e-6}) else {
            throw SketchError.invalid("Each section must enclose area in its own plane.")
        }
        let x = simd_normalize(axis), z = simd_normalize(normal), y = simd_cross(z,x)
        let flat = pts.map { SIMD2(simd_dot($0-pts[0],x), simd_dot($0-pts[0],y)) }
        let area = try Curve.checkedPolygonArea(flat)
        return (pts,flat,area > 0 ? z : -z)
    }

    private func skin(_ paths:[SpatialSketch]) throws -> [[Point]] {
        let loops = paths.dropLast(railCount)
        var previousNormal: Point?
        var raw = [[Point]]()
        for path in loops {
            let section = try Self.planarSection(path)
            if let previous = previousNormal, simd_dot(section.normal,previous) < -1e-8 {
                guard matchCorners == true else {
                    throw SketchError.invalid("Reverse the section winding or enable Match corners.")
                }
                previousNormal = -section.normal
                raw.append(Array(section.vertices.reversed()))
            } else {
                previousNormal = section.normal
                raw.append(section.vertices)
            }
        }
        let profiles = try aligned(raw)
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
        let order = anchors.indices.sorted { anchors[$0] < anchors[$1] }
        for k in 0..<(profiles.count-1) {
            let a=profiles[k],b=profiles[k+1]
            for i in 0..<steps {
                let t=Double(i)/Double(steps)
                var ring = a.indices.map { a[$0]+(b[$0]-a[$0])*t }
                let deltas=anchors.indices.map { guides[$0][k*steps+i]-ring[anchors[$0]] }
                let p=ring[anchors[0]],d=ring[anchors.last!]-p
                if railCount==2 && simd_length(d)<1e-6 { throw SketchError.invalid("The two rail anchors cross.") }
                for j in ring.indices {
                    let f=railCount != 2 ? 0 : simd_dot(ring[j]-p,d)/simd_length_squared(d)
                    if railCount <= 2 {
                        ring[j] += deltas[0] + (deltas.last!-deltas[0])*f
                    } else {
                        // Piecewise interpolation around the perimeter keeps
                        // every guide exact at each sampled cross section.
                        let left = order.last(where:{ anchors[$0] <= j }) ?? order.last!
                        let right = order.first(where:{ anchors[$0] > j }) ?? order[0]
                        let gap = (anchors[right]-anchors[left]+ring.count) % ring.count
                        let step = (j-anchors[left]+ring.count) % ring.count
                        ring[j] += deltas[left] + (deltas[right]-deltas[left])*(Double(step)/Double(gap))
                    }
                }
                rings.append(ring)
            }
        }
        return rings + [profiles.last!]
    }
}

extension GeometryService {
    func spatialLoft(_ p:SpatialLoft, paths:[SpatialSketch], id:CADID) async throws -> Solid {
        if p.profile == .pipe {
            try p.validate(count:paths.count)
            return try await routedPipe(p,sketch:paths[0],id:id)
        }
        let rings=try p.sections(paths)
        let points=rings.flatMap { $0 }
        let kind: Int32 = p.profile == .circle ? 1 : p.profile == .ellipse ? 2 : p.profile == .rectangle && p.wall>0 ? 3 : 0
        return try await runSolid { result in
            points.map { MCGPoint(x:$0.x,y:$0.y,z:$0.z) }.withUnsafeBufferPointer { buffer in
                id.description.withCString { seed in
                    mcg_spatial_loft(buffer.baseAddress,rings.count,rings[0].count,kind,
                                     p.wall,p.ruled ? 1:0,seed,result)
                }
            }
        }
    }
}

extension SpatialSketch {
    /// Verify every corner before passing a tangent-continuous spine to OCCT.
    public func pipeSchedule(diameter: Double) throws -> BendSchedule {
        let route = try schedule()
        for (index,leg) in route.legs.enumerated() {
            if let bend = leg.bend {
                guard bend.radiusMM > diameter/2 + 1e-5 else {
                    throw SketchError.invalid("At station \(bend.station), the bend radius must exceed the outside tube radius.")
                }
            } else if index+1 < route.legs.count || closed {
                let next = route.legs[(index+1) % route.legs.count]
                let change = simd_normalize(next.end-next.start) - simd_normalize(leg.end-leg.start)
                guard simd_length(change) < 1e-7 else {
                    throw SketchError.invalid("Set a bend radius at station \(leg.toStation) for a tangent pipe.")
                }
            }
        }
        return route
    }
}

extension GeometryService {
    private func routedPipe(_ design: SpatialLoft, sketch: SpatialSketch, id: CADID) async throws -> Solid {
        let route = try sketch.pipeSchedule(diameter:design.width)
        return try await runSolid { result in
            func point(_ p: SIMD3<Double>) -> MCGPoint { MCGPoint(x:p.x, y:p.y, z:p.z) }
            let edges = route.legs.map { leg in
                MCGRouteEdge(start:point(leg.start), end:point(leg.end),
                             midpoint:point(leg.bend?.position(0.5) ?? leg.end),
                             exitPoint:point(leg.bend?.end ?? leg.end), hasBend:leg.bend == nil ? 0:1)
            }
            return edges.withUnsafeBufferPointer { buffer in
                id.description.withCString { seed in
                    mcg_routed_pipe(buffer.baseAddress,buffer.count,design.width/2,design.wall,route.lengthMM,seed,result)
                }
            }
        }
    }
}
