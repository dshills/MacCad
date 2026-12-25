import Foundation
import MacCadGeometry
import MacCadSketch
import simd

public struct SpatialLoft: Equatable, Codable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Profile: String, CaseIterable, Codable, Sendable { case circle, pipe, ellipse, rectangle, polygon, sketch, sections }
    public var profile: Profile
    /// Optional manufacturing limits on an open pipe. Store the recipe, never a
    /// cached cut length that could become stale when the driving sketch changes.
    public var lineStock: LineStock?
    public struct Control: Equatable, Codable, Sendable {
        public var fraction, scale, twistDegrees: Double; public var heightScale: Double?; public var offset: SIMD2<Double>?
        public init(fraction: Double, scale: Double, twistDegrees: Double = 0, heightScale: Double? = nil, offset: SIMD2<Double>? = nil) {
            self.heightScale = heightScale; self.offset = offset; self.fraction = fraction; self.scale = scale; self.twistDegrees = twistDegrees
        }
    }

    public var controls: [Control]?; public var endHeightScale: Double?; public var endOffset: SIMD2<Double>?
    public var ease, fixedUp, matchCorners, cubic: Bool?; public var startNormal, endNormal: Double?

    private var keys: [Control] {
        [Control(fraction:0, scale:1)] + (controls ?? []) + [Control(fraction:1, scale:endScale, twistDegrees:twist, heightScale:endHeightScale, offset:endOffset)]
    }

    private func validateControls() throws {
        guard (controls?.count ?? 0) <= 12 else { throw SketchError.invalid("Use up to 12 intermediate sweep stations.") }
        guard fixedUp != true || up != nil else { throw SketchError.invalid("Set a start axis to hold it along the path.") }
        guard profile == .sections || matchCorners != true else { throw SketchError.invalid("Corner matching is for lofts.") }
        if profile == .pipe || profile == .sections {
            guard controls?.isEmpty != false, fixedUp != true, endHeightScale == nil, endOffset == nil, ease != true else {
                throw SketchError.invalid("Intermediate scale and twist require a variable sweep.")
            }
        }
        if cubic == true {
            guard profile == .sections, !ruled, (0...3).contains(startNormal ?? 0), (0...3).contains(endNormal ?? 0) else {
                throw SketchError.invalid("For a cubic section loft, disable Ruled and use end weights between 0 and 3.")
            }
            guard railCount == 0 || ((startNormal ?? 0) == 0 && (endNormal ?? 0) == 0) else {
                throw SketchError.invalid("Set both end weights to zero when guide tangents control the ends.")
            }
        } else if (startNormal ?? 0) != 0 || (endNormal ?? 0) != 0 {
            throw SketchError.invalid("Normal end weights require a cubic loft.")
        }
        let track = keys
        var rotation = 0.0
        for (a,b) in zip(track,track.dropFirst()) {
            guard b.fraction-a.fraction >= 0.0001, (0.01...100).contains(b.scale), abs(b.twistDegrees) <= 720,
                  profile != .circle || b.twistDegrees == 0 else {
                throw SketchError.invalid("Use increasing interior fractions, scale 0.01–100 and twist within ±720° on non-round profiles.")
            }
            let h = b.heightScale ?? b.scale
            guard (0.01...100).contains(h), simd_length(b.offset ?? .zero) < 1e5,
                  profile != .circle || b.heightScale == nil else {
                throw SketchError.invalid("Use finite offsets and a height scale of 0.01–100 on a noncircular profile.")
            }
            if profile == .ellipse && width*b.scale <= height*h {
                throw SketchError.invalid("Each elliptical section must stay wider than it is tall.")
            }
            rotation += abs(b.twistDegrees-a.twistDegrees)
        }
        guard rotation <= 1440 else { throw SketchError.invalid("Reduce the cumulative twist below four revolutions.") }
    }

    public var width, height, endScale, twist: Double; public var up: Point?
    public var polygon: [SIMD2<Double>]?; public var wall: Double; public var ruled: Bool; public var railCount: Int

    public init(profile: Profile = .circle, width: Double = 8, height: Double = 4, endScale: Double = 1,
                twist: Double = 0, up: Point? = nil, polygon: [SIMD2<Double>]? = nil,
                wall: Double = 0, ruled: Bool = false, railCount: Int = 0,
                controls: [Control]? = nil, fixedUp: Bool? = nil, matchCorners: Bool? = nil,
                cubic: Bool? = nil, startNormal: Double? = nil, endNormal: Double? = nil, endHeightScale: Double? = nil,
                endOffset: SIMD2<Double>? = nil, ease: Bool? = nil, lineStock: LineStock? = nil) {
        self.lineStock = lineStock
        self.endHeightScale = endHeightScale; self.endOffset = endOffset; self.ease = ease
        self.cubic = cubic; self.startNormal = startNormal; self.endNormal = endNormal
        self.profile = profile; self.width = width; self.height = height; self.endScale = endScale
        self.twist = twist; self.up = up; self.polygon = polygon; self.wall = wall; self.ruled = ruled
        self.railCount = railCount
        self.controls = controls; self.fixedUp = fixedUp; self.matchCorners = matchCorners
    }

    func validate(count: Int) throws {
        try validateControls()
        if let lineStock {
            guard profile == .pipe else { throw SketchError.invalid("Choose Pipe to plan hose or cable stock.") }
            try lineStock.validate()
        }
        let minimumWidth = keys.map { key in
            profile == .rectangle ? min(width*key.scale,height*(key.heightScale ?? key.scale)) : width*key.scale
        }.min() ?? 0
        let validWall = wall == 0 || ([.circle,.pipe,.rectangle].contains(profile) && wall > 0 &&
                                       2*wall < minimumWidth-0.001)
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
        try sections(paths, solvedPoints: nil)
    }

    func sections(_ paths: [SpatialSketch], solvedPoints: [[Point]?]?) throws -> [[Point]] {
        try validate(count:paths.count)
        if profile == .sections { return try skin(paths, solvedPoints: solvedPoints) }
        guard profile != .pipe else { throw SketchError.invalid("A pipe follows the bend schedule directly.") }
        let path = paths[0]
        guard !path.closed, !path.hasBends else { throw SketchError.invalid("For a closed or radiused route, select Pipe.") }
        // Sample cubic spans even on long routes. A midpoint alone misses
        // the two lobes of an S curve with matching endpoint tangents.
        let spans = max(1, path.stations.count - 1)
        let samples = try path.samples(subdivisions: max(3, min(6, 108 / spans)), solvedPoints: solvedPoints?.first ?? nil)
        let chords = zip(samples, samples.dropFirst()).map { simd_distance($0, $1) }
        guard chords.allSatisfy({ $0 > 1e-6 }) else { throw SketchError.invalid("A path segment collapses.") }
        let total = chords.reduce(0, +)
        // Merge exact control locations with sampled path vertices. Resolve
        // each interval separately so even reversing twists keep their peaks.
        let track = keys
        var centers = [samples[0]], scales = [1.0], angles = [0.0]
        var heights = [1.0], offsets = [SIMD2<Double>.zero]
        func blend(_ u: Double) -> Double { ease == true ? u*u*(3-2*u) : u }
        var distance = 0.0, key = 1
        for (i, chord) in chords.enumerated() {
            let f0 = distance/total
            distance += chord
            let f1 = distance/total
            var cursor = f0
            while cursor < f1 {
                let a = track[key-1], b = track[key]
                let stop = min(b.fraction,f1)
                let t = blend((stop-a.fraction)/(b.fraction-a.fraction))
                let target = a.twistDegrees + t*(b.twistDegrees-a.twistDegrees)
                let turnSteps = Int(ceil(abs(target-angles.last!)/(ease == true ? 16 : 24)))
                let blendSteps = ease == true ? Int(ceil(6*(stop-cursor)/(b.fraction-a.fraction))) : 1
                let steps = max(1,turnSteps,blendSteps)
                for j in 1...steps {
                    let fraction = cursor + (stop-cursor)*Double(j)/Double(steps)
                    let u = blend((fraction-a.fraction)/(b.fraction-a.fraction))
                    let center = samples[i] + (samples[i+1]-samples[i])*((fraction-f0)/(f1-f0))
                    if simd_distance(centers.last!,center) <= 1e-7 { continue }
                    centers.append(center)
                    scales.append(a.scale + u*(b.scale-a.scale))
                    let ah = a.heightScale ?? a.scale, bh = b.heightScale ?? b.scale
                    heights.append(ah + u*(bh-ah))
                    let start = a.offset ?? .zero, end = b.offset ?? .zero
                    offsets.append(start+(end-start)*u)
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
            let lateral = simd_quatd(angle:angles[i] * .pi / 180, axis:tangent).act(axis)
            let vertical = simd_cross(tangent,lateral)
            let x = lateral*scales[i], y = vertical*heights[i]
            let anchor = origin + lateral*offsets[i].x + vertical*offsets[i].y
            if profile == .circle || profile == .ellipse {
                result.append([anchor,anchor+x*hw,anchor+y*(profile == .ellipse ? hh : hw)])
            } else {
                result.append(profile2D.map { anchor + x * $0.x + y * $0.y })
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

    private static func planarSection(_ path: SpatialSketch, solvedPoints: [Point]? = nil) throws -> (vertices:[Point], points:[SIMD2<Double>], normal:Point) {
        guard path.closed, !path.smooth, !path.hasBends else {
            throw SketchError.invalid("Use closed straight-sided sketches for the sections.")
        }
        let pts = try solvedPoints ?? path.solved()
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

    // Convert per-corner Hermite derivatives to cubic Bezier poles. A rail
    // overrides the derivative at that vertex, including its authored handles.
    // The shared derivative at each interior ring gives C1 joins along a strip.
    private func cubicPoles(_ profiles:[[Point]], normals:[Point], anchors:[Int], rails:[SpatialSketch], railKnots:[[Point]]) throws -> [[Point]] {
        let count = profiles.count, corners = profiles[0].count
        var derivatives = Array(repeating:[Point](),count:count)
        for j in 0..<corners {
            let path = SpatialSketch(profiles.map { .init($0[j]) })
            let directions = try path.hermiteTangents()
            for i in profiles.indices {
                var direction = directions[i]
                let weight = i == 0 ? startNormal ?? 0 : (i == count-1 ? endNormal ?? 0 : 0)
                if weight > 0 {
                    let normal = normals[i], dot = simd_dot(normal,direction)
                    guard abs(dot) > 1e-6 else { throw SketchError.invalid("The end direction lies in its section plane.") }
                    direction = normal * (dot * weight)
                }
                derivatives[i].append(direction)
            }
        }
        for (index, (j, rail)) in zip(anchors, rails).enumerated() {
            let directions = try rail.tangents(railKnots[index])
            for i in profiles.indices { derivatives[i][j] = directions[i] }
        }
        var poles = [profiles[0]]
        for i in 1..<count {
            let previous = profiles[i-1], current = profiles[i]
            poles.append(previous.indices.map { previous[$0] + derivatives[i-1][$0]/3 })
            poles.append(current.indices.map { current[$0] - derivatives[i][$0]/3 })
            poles.append(current)
        }
        return poles
    }

    private func skin(_ paths:[SpatialSketch], solvedPoints: [[Point]?]? = nil) throws -> [[Point]] {
        let loopCount = paths.count - railCount
        var normals = [Point]()
        var previousNormal: Point?
        var raw = [[Point]]()
        for idx in 0..<loopCount {
            let section = try Self.planarSection(paths[idx], solvedPoints: solvedPoints?[idx])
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
            normals.append(previousNormal!)
        }
        let profiles = try aligned(raw)
        if railCount==0 && cubic != true { return profiles }
        let steps=6
        var anchors=[Int](), guides=[[Point]](), railKnots=[[Point]]()
        for offset in 0..<railCount {
            let idx = loopCount + offset
            let rail = paths[idx]
            let knots = try solvedPoints?[idx] ?? rail.solved()
            guard rail.smooth, !rail.closed, knots.count==profiles.count,
                  let j=profiles[0].firstIndex(where:{simd_distance($0,knots[0])<1e-5}), !anchors.contains(j),
                  profiles.indices.allSatisfy({simd_distance(profiles[$0][j],knots[$0])<1e-5}) else {
                throw SketchError.invalid("Each smooth rail needs a station on the same distinct corner of every section.")
            }
            anchors.append(j)
            railKnots.append(knots)
            if cubic != true { guides.append(try rail.samples(subdivisions:steps, solvedPoints: knots)) }
        }
        if cubic == true {
            return try cubicPoles(profiles,normals:normals,anchors:anchors,rails:Array(paths.suffix(railCount)),railKnots:railKnots)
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
    func spatialLoft(_ p:SpatialLoft, paths:[SpatialSketch], solvedPoints: [[SpatialSketch.Point]?]? = nil, id:CADID) async throws -> Solid {
        try await runSolid(loftBuilder(p, paths: paths, solvedPoints: solvedPoints, id: id))
    }

    func loftBuilder(_ p: SpatialLoft, paths: [SpatialSketch], solvedPoints: [[SpatialSketch.Point]?]? = nil, id: CADID) throws -> SolidBuilder {
        if p.profile == .pipe {
            try p.validate(count:paths.count)
            return try routedPipe(p,sketch:paths[0],id:id)
        }
        let rings=try p.sections(paths, solvedPoints: solvedPoints)
        let points=rings.flatMap { $0 }
        let kind: Int32 = p.cubic == true ? 4 : p.profile == .circle ? 1 : p.profile == .ellipse ? 2 : p.profile == .rectangle && p.wall>0 ? 3 : 0
        return { result in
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

extension SpatialLoft {
    public struct LineStock: Equatable, Codable, Sendable {
        public var minBendRadiusMM, endStraightMM, minStraightMM, slackMM, incrementMM: Double
        public var stockMM: Double?

        public init(minBendRadiusMM: Double = 0, endStraightMM: Double = 0, minStraightMM: Double = 0,
                    slackMM: Double = 0, incrementMM: Double = 0, stockMM: Double? = nil) {
            self.minBendRadiusMM = minBendRadiusMM
            self.endStraightMM = endStraightMM
            self.minStraightMM = minStraightMM
            self.slackMM = slackMM
            self.incrementMM = incrementMM
            self.stockMM = stockMM
        }

        fileprivate func validate() throws {
            guard [minBendRadiusMM, endStraightMM, minStraightMM, slackMM, incrementMM, stockMM ?? 0]
                .allSatisfy({ (0...1e9).contains($0) }), incrementMM == 0 || incrementMM >= 0.001 else {
                throw SketchError.invalid("Use nonnegative line dimensions up to 10⁹ mm. Use a cut increment of at least 0.001 mm or zero for exact length.")
            }
        }
    }

    public struct LinePlan: Equatable, Encodable, Sendable {
        public struct Span: Equatable, Encodable, Sendable {
            public let fromStation, toStation: Int
            public let startMM, endMM: Double
            public let radiusMM: Double?
            public let actualMM, minimumMM: Double
            public let passed: Bool
        }
        public let centerlineMM, requiredMM, cutMM: Double
        public let remainingMM: Double?
        public let schedule: SpatialSketch.BendSchedule
        public let spans: [Span]
        public let passed: Bool

        public var csv: String {
            func n(_ value: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value) }
            var lines = ["From station,To station,Check,Start mm,End mm,Actual mm,Minimum mm,Span passed,Centerline mm,With slack mm,Cut mm,Remaining mm,Plan passed"]
            let totals = [n(centerlineMM), n(requiredMM), n(cutMM), remainingMM.map(n) ?? "", String(passed)]
            for s in spans {
                let measure = s.radiusMM == nil ? "Straight" : "Bend radius"
                let values = [String(s.fromStation), String(s.toStation), measure, n(s.startMM), n(s.endMM),
                              n(s.actualMM), n(s.minimumMM), String(s.passed)]
                lines.append((values + totals).joined(separator: ","))
            }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    /// MOD-142. Measure uninterrupted tangents, even across collinear guide points.
    /// Slack and rounding affect the blank, never the geometry or bend positions.
    public func linePlan(for path: SpatialSketch) throws -> LinePlan? {
        guard let spec = lineStock else { return nil }
        try validate(count: 1)
        guard !path.closed else { throw SketchError.invalid("Use an open route with two ends to plan hose or cable stock.") }
        let schedule = try path.pipeSchedule(diameter: width)
        guard let layout = schedule.layout else { throw SketchError.invalid("Round every corner to plan line stock.") }
        var spans: [LinePlan.Span] = []
        var previous = 1
        var position = 0.0
        func span(to station: Int, end: Double, radius: Double? = nil, minimum: Double) {
            let actual = radius ?? (end - position)
            spans.append(.init(fromStation: previous, toStation: station, startMM: position, endMM: end,
                               radiusMM: radius, actualMM: actual, minimumMM: minimum, passed: actual + 1e-8 >= minimum))
            previous = station
            position = end
        }
        for bend in layout.rows {
            span(to: bend.station, end: position + bend.feedMM,
                 minimum: previous == 1 ? spec.endStraightMM : spec.minStraightMM)
            span(to: bend.station, end: bend.developedMM, radius: bend.radiusMM, minimum: spec.minBendRadiusMM)
        }
        // With no bend the two end fittings share the same continuous straight.
        span(to: path.stations.count, end: schedule.lengthMM,
             minimum: spec.endStraightMM * (layout.rows.isEmpty ? 2 : 1))
        let required = schedule.lengthMM + spec.slackMM
        let cut = spec.incrementMM == 0 ? required : max(required, ceil((required - 1e-8) / spec.incrementMM) * spec.incrementMM)
        let remaining = spec.stockMM.map { $0 - cut }
        return LinePlan(centerlineMM: schedule.lengthMM, requiredMM: required, cutMM: cut, remainingMM: remaining,
                        schedule: schedule, spans: spans, passed: spans.allSatisfy(\.passed) && (remaining ?? 0) >= -1e-8)
    }
}

extension GeometryService {
    private func routedPipe(_ design: SpatialLoft, sketch: SpatialSketch, id: CADID) throws -> SolidBuilder {
        guard design.lineStock == nil || !sketch.closed else {
            throw SketchError.invalid("Use an open route with two ends to plan hose or cable stock.")
        }
        let route = try sketch.pipeSchedule(diameter:design.width)
        return { result in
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
