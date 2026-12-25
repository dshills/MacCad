import MacCadSketch
import Foundation
import simd

/// MOD-103. A billet in its own reference frame, centered on XY and spanning 0...length on Z.
/// A sequence can re-evaluate the same immutable blank at any time, in either direction.
public struct FactoryStock: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case turn, bore, face, groove, thread, mill, drill
    }

    /// Lathe coordinates are (radius, 0, axial position). Thread dimensions are radial
    /// depth and axial pitch. A flat-ended cutter approaches from +Z for mill/drill.
    public struct Cut: Codable, Equatable, Sendable {
        public var kind: Kind
        public var start, end: Point
        public var radius: Double
        public var pitch, depth: Double?

        public init(kind: Kind, start: Point, end: Point, radius: Double = 0,
                    pitch: Double? = nil, depth: Double? = nil) {
            self.kind = kind; self.start = start; self.end = end
            self.radius = radius; self.pitch = pitch; self.depth = depth
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(kind: c.decode(Kind.self, forKey: .kind),
                          start: c.decode(Point.self, forKey: .start), end: c.decode(Point.self, forKey: .end),
                          radius: c.decodeIfPresent(Double.self, forKey: .radius) ?? 0,
                          pitch: c.decodeIfPresent(Double.self, forKey: .pitch),
                          depth: c.decodeIfPresent(Double.self, forKey: .depth))
        }

        public func tip(at fraction: Double) -> Point {
            if fraction <= 0 { return start }
            if fraction >= 1 { return end }
            return start + (end - start) * fraction
        }
    }

    public var diameter, insideDiameter, width, depth: Double?
    public var minimumWallMM: Double?

    /// MOD-111. The profile is linear between stations, so a minimum lies at
    /// an endpoint. At threads use the full root depth as a lower bound.
    public func thinnestWall(_ cuts: [Cut]) throws -> Double? {
        guard diameter != nil, !cuts.contains(where: { $0.kind == .mill || $0.kind == .drill }) else { return nil }
        try validate()
        for cut in cuts { try validate(cut) }
        let remaining = try sections(cuts)
        // A land turned below the bore leaves no band to measure. Facing it away
        // or parting it off with a groove is intentional.
        let faced = try sections(cuts.filter { $0.kind == .face || $0.kind == .bore })
        let turned = try sections(cuts.filter { $0.kind != .face && $0.kind != .groove }.map { cut -> Cut in
            var crest = cut
            if crest.kind == .thread { crest.kind = .turn }
            return crest
        })
        let destroyed = faced.contains { land in
            let kept = turned.reduce(0.0) { $0 + max(0,min($1.b,land.b)-max($1.a,land.a)) }
            return kept < land.b-land.a-1e-7
        }
        if destroyed { return 0 }
        return remaining.compactMap { band -> Double? in
            guard max(band.inner.x,band.inner.y) > 0 else { return nil }
            let wall = band.outer - band.inner
            return min(wall.x,wall.y) - (band.thread?.depth ?? 0)
        }.min()
    }
    public var length: Double
    public init(diameter: Double, length: Double, insideDiameter: Double? = nil) {
        self.insideDiameter = insideDiameter
        self.diameter = diameter; self.length = length
    }
    public init(width: Double, depth: Double, length: Double) {
        self.width = width; self.depth = depth; self.length = length
    }

    public var initialVolumeMM3: Double {
        if let diameter {
            let bore = insideDiameter ?? 0
            return Double.pi * (diameter - bore) * (diameter + bore) * 0.25 * length
        }
        return (width ?? 0) * (depth ?? 0) * length
    }

    public func validate() throws {
        let size = 0.01...100_000.0
        if let limit = minimumWallMM, diameter == nil || !size.contains(limit) {
            throw ModelInputError("Choose a round blank and a minimum wall of 0.01 to 100,000 mm.")
        }
        if let bore = insideDiameter {
            guard let diameter, size.contains(bore), bore < diameter else {
                throw ModelInputError("Use an inside diameter smaller than the round stock diameter.")
            }
        }
        guard size.contains(length),
              diameter.map({ size.contains($0) && width == nil && depth == nil }) ??
              (size.contains(width ?? 0) && size.contains(depth ?? 0)) else {
            throw ModelInputError("Enter stock length and either diameter or rectangular width and depth in 0.01–100,000 mm.")
        }
    }

    public func validate(_ cut: Cut) throws {
        try validate()
        let a = cut.start, b = cut.end
        guard simd_length(a) <= 1e6, simd_length(b) <= 1e6, (0...100_000).contains(cut.radius),
              cut.kind == .thread || (cut.pitch == nil && cut.depth == nil) else {
            throw ModelInputError("Check the cutter position and radius. Only a thread takes pitch and depth.")
        }
        if cut.kind == .mill || cut.kind == .drill {
            let plunge = a.x == b.x && a.y == b.y && a.z > b.z
            guard cut.radius >= 0.001, plunge || (cut.kind == .mill && a.z == b.z && a != b) else {
                throw ModelInputError("Use a positive cutter radius, plunge along −Z or mill a straight segment at constant depth.")
            }
            return
        }
        guard let diameter, a.y == 0, b.y == 0, min(a.x,b.x) >= 0 else {
            throw ModelInputError("Use round stock and lathe tool positions [radius, 0, Z].")
        }
        if cut.kind == .face {
            guard a.x >= diameter/2, a.x > b.x, a.z == b.z else {
                throw ModelInputError("Face inward from the outside of the billet at a fixed Z.")
            }
            return
        }
        guard abs(a.z-b.z) > 1e-7, min(a.x,b.x) > 0 else {
            throw ModelInputError("Specify positive cutting radii and distinct axial positions.")
        }
        if cut.kind == .thread {
            guard a.x == b.x, let pitch = cut.pitch, let depth = cut.depth,
                  (0.01...10_000).contains(pitch), abs(a.z-b.z)/pitch <= 256,
                  depth > 0, depth < a.x else {
                throw ModelInputError("Thread a cylindrical land using a positive pitch and root radius, up to 256 turns.")
            }
        }
    }

    /// MOD-107. A vertical cutter sweeps a disk along its XY centerline.
    /// Merely touching the outside or staying inside a pilot removes nothing.
    func intersectsCutter(_ cut: Cut) -> Bool {
        guard cut.end.z < length else { return false }
        let a = Point2(cut.start.x,cut.start.y), b = Point2(cut.end.x,cut.end.y)
        let step = b-a, squared = simd_length_squared(step)
        func distance(to p: Point2) -> Double {
            let t = squared == 0 ? 0 : min(1,max(0,simd_dot(p-a,step)/squared))
            return simd_distance(a+t*step,p)
        }
        if let diameter {
            return distance(to:.zero) < diameter/2 + cut.radius &&
                max(simd_length(a),simd_length(b)) + cut.radius > (insideDiameter ?? 0)/2
        }
        guard let width, let depth else { return false }
        let half = Point2(width/2,depth/2)
        // The nearest pair is at a tool endpoint or a box corner unless
        // the centerline crosses the box. Clip that case to both slabs.
        for p in [a,b] where simd_distance(p,simd_clamp(p,-half,half)) < cut.radius { return true }
        if [half,-half,Point2(half.x,-half.y),Point2(-half.x,half.y)].contains(where: {
            distance(to:$0) < cut.radius
        }) { return true }
        var start = 0.0, end = 1.0
        for j in 0...1 {
            if step[j] == 0 {
                if abs(a[j]) > half[j] { return false }
                continue
            }
            let t = (-half[j]-a[j])/step[j], u = (half[j]-a[j])/step[j]
            start = max(start,min(t,u))
            end = min(end,max(t,u))
        }
        return start <= end
    }

    public struct Vertex: Equatable, Sendable {
        public let position, normal: Point
    }

    public struct Result: Sendable {
        public let vertices: [Vertex]
        public let indices: [UInt32]
        public let initialVolumeMM3, volumeMM3: Double
        public var removedMM3: Double { initialVolumeMM3 - volumeMM3 }

        /// Sorted distances in mm to all forward intersections of a cutting-plane
        /// probe with the display mesh. Shared edges contribute one reading.
        public func rayHits(origin: Point, direction: Point) -> [Double] {
            guard simd_length(direction) > 1e-12 else { return [] }
            let d = simd_normalize(direction)
            var hits: [Double] = []
            for i in stride(from: 0, to: indices.count, by: 3) {
                let a = vertices[Int(indices[i])].position
                let e = vertices[Int(indices[i+1])].position - a
                let f = vertices[Int(indices[i+2])].position - a
                let cross = simd_cross(d, f)
                let det = simd_dot(e, cross)
                if abs(det) <= 1e-13 { continue }
                let v = origin - a
                let u = simd_dot(v, cross) / det
                if u < -1e-9 || u > 1+1e-9 { continue }
                let q = simd_cross(v,e)
                let w = simd_dot(d,q) / det
                if w < -1e-9 || u+w > 1+1e-9 { continue }
                let t = simd_dot(f,q) / det
                if t >= -1e-9 { hits.append(max(0,t)) }
            }
            hits.sort()
            var distinct: [Double] = []
            for h in hits where h - (distinct.last ?? -1) > 1e-7 { distinct.append(h) }
            return distinct
        }
    }

    /// Axisymmetric volumes and helical bands are integrated analytically.
    /// Slot and drill losses are measured from the clipped polygonal cutter sweeps.
    public func evaluate(cuts: [Cut], progress: [Double], resolution: Int = 96, mesh: Bool = true) throws -> Result {
        try validate()
        guard cuts.count == progress.count, cuts.count <= 256, (12...256).contains(resolution),
              progress.allSatisfy({ (0...1).contains($0) }) else {
            throw ModelInputError("Use 12–256 sectors and one progress fraction from zero to one for each of up to 256 cuts.")
        }
        var lathe = [Cut](), milling = [Cut]()
        if let bore = insideDiameter {
            lathe.append(.init(kind:.bore,start:[bore/2,0,length],end:[bore/2,0,0]))
        }
        for (source, fraction) in zip(cuts,progress) {
            try validate(source)
            if fraction == 0 { continue }
            var c = source
            c.end = c.tip(at: fraction)
            if c.kind == .mill || c.kind == .drill {
                if c.end.z < length { milling.append(c) }
            } else { lathe.append(c) }
        }
        var shell = Shell()
        var volume = initialVolumeMM3
        let draw = mesh || !milling.isEmpty
        if let diameter {
            volume = try shell.revolve(radius: diameter/2, length: length, cuts: lathe, sectors: resolution, draw: draw)
        } else if draw, let width, let depth {
            shell.block(width, depth, length)
        }
        if !milling.isEmpty {
            let before = shell.volume
            for cut in milling {
                try Task.checkCancellation()
                try shell.subtract(cut, sectors: resolution)
            }
            let after = shell.volume
            volume = after <= 1e-10 ? 0 : max(0, volume - max(0, before - after))
        }
        return Result(vertices: mesh ? shell.vertices : [], indices: mesh ? shell.indices : [],
                      initialVolumeMM3: initialVolumeMM3, volumeMM3: max(0,min(initialVolumeMM3,volume)))
    }
}

private extension FactoryStock {
    struct Shell {
        var vertices: [Vertex] = []
        var indices: [UInt32] = []

        var volume: Double {
            var sum = 0.0
            for i in stride(from: 0, to: indices.count, by: 3) {
                let a = vertices[Int(indices[i])].position
                let b = vertices[Int(indices[i+1])].position
                let c = vertices[Int(indices[i+2])].position
                sum += simd_dot(a,simd_cross(b,c))
            }
            return abs(sum)/6
        }

        func checkSize() throws {
            if indices.count > 1_500_000 || vertices.count > 1_200_000 {
                throw ModelInputError("Use fewer machining passes or lower the stock display resolution.")
            }
        }

        mutating func triangle(_ start: UInt32, _ b: UInt32, _ c: UInt32) {
            let a = vertices[Int(start)]
            let n = simd_cross(vertices[Int(b)].position-a.position, vertices[Int(c)].position-a.position)
            guard simd_length_squared(n) > 1e-24 else { return }
            indices.append(start)
            if simd_dot(n,a.normal) > 0 { indices.append(b); indices.append(c) }
            else { indices.append(c); indices.append(b) }
        }

        mutating func quad(_ a: Point, _ b: Point, _ c: Point, _ d: Point, _ normal: Point) {
            quad(Vertex(position:a,normal:normal), Vertex(position:b,normal:normal),
                 Vertex(position:c,normal:normal), Vertex(position:d,normal:normal))
        }

        mutating func quad(_ a: Vertex, _ b: Vertex, _ c: Vertex, _ d: Vertex) {
            let n = UInt32(vertices.count)
            vertices.append(a); vertices.append(b); vertices.append(c); vertices.append(d)
            triangle(n,n+1,n+2)
            triangle(n,n+2,n+3)
        }

        mutating func block(_ w: Double, _ d: Double, _ l: Double) {
            let a = Point(-w/2,-d/2,0), b = Point(w/2,d/2,l)
            for axis in 0..<3 {
                let i = (axis+1)%3, j = (axis+2)%3
                for side in [false,true] {
                    var p = a, x = Point.zero, y = Point.zero, n = Point.zero
                    if side { p[axis] = b[axis] }
                    n[axis] = side ? 1 : -1
                    x[i] = b[i]-a[i]; y[j] = b[j]-a[j]
                    quad(p,p+x,p+x+y,p+y,n)
                }
            }
        }
    }
}

private extension FactoryStock {
    /// An axial interval bounded by straight lines in the meridian. The active
    /// tool can change at a station or where two tapered paths intersect.
    struct Band {
        let a,b: Double
        let inner,outer: SIMD2<Double>
        let thread: Cut?
        var volume: Double {
            func square(_ r: SIMD2<Double>) -> Double { (r.x*r.x + r.x*r.y + r.y*r.y)/3 }
            var outside = square(outer)
            if let t = thread, let depth = t.depth {
                let r = outer.x, root = r-depth
                // 1/8 pitch root and crest, two straight 3/8-pitch flanks.
                outside = (r*r + root*root)/8 + 0.75*square([r,root])
            }
            return .pi*(b-a)*(outside - square(inner))
        }
    }

    struct Pass {
        let a,b,origin,radius,slope: Double
        let bore: Bool
        func at(_ z: Double) -> Double { radius + slope*(z-origin) }
    }

    static func bands(_ radius: Double, _ length: Double, _ cuts: [Cut]) throws -> [Band] {
        var passes = [Pass(a:0,b:length,origin:0,radius:radius,slope:0,bore:false),
                      Pass(a:0,b:length,origin:0,radius:0,slope:0,bore:true)]
        var threads = [Cut]()
        var marks: Set<Double> = [0,length]
        for c in cuts {
            let p = c.start,q = c.end
            let lo = max(0,c.kind == .face ? p.z : min(p.z,q.z))
            let hi = min(length,c.kind == .face ? length : max(p.z,q.z))
            guard hi-lo > 1e-9 else { continue }
            let slope = c.kind == .face ? 0 : (q.x-p.x)/(q.z-p.z)
            let next = Pass(a:lo,b:hi,origin:q.z,radius:q.x,slope:slope,bore:c.kind == .bore)
            for old in passes where old.slope != slope {
                let cross = lo + (old.at(lo) - next.at(lo))/(slope - old.slope)
                if cross > max(old.a,lo), cross < min(old.b,hi) { marks.insert(cross) }
            }
            passes.append(next); marks.insert(lo); marks.insert(hi)
            if c.kind == .thread { threads.append(c) }
        }
        let sorted = marks.sorted()
        var result = [Band]()
        for (lo,hi) in zip(sorted,sorted.dropFirst()) where hi-lo > 1e-9 {
            let z = (lo+hi)/2
            var inside = passes[1], outside = passes[0]
            for p in passes where p.a <= z && z <= p.b {
                if p.bore {
                    if p.at(z) > inside.at(z) { inside = p }
                } else if p.at(z) < outside.at(z) { outside = p }
            }
            if outside.at(z) <= inside.at(z) { continue }
            var thread: Cut?
            for t in threads where min(t.start.z,t.end.z) <= z && z <= max(t.start.z,t.end.z) {
                let root = t.start.x - (t.depth ?? 0)
                if outside.at(z) <= root { continue }
                guard abs(outside.at(z) - t.start.x) < 1e-8, outside.slope == 0,
                      root > max(inside.at(lo),inside.at(hi)), thread == nil || thread == t else {
                    throw ModelInputError("Keep each thread on a separate cylindrical land, with its root outside the bore.")
                }
                thread = t
            }
            let a = SIMD2(inside.at(lo),inside.at(hi)), b = SIMD2(outside.at(lo),outside.at(hi))
            if let last = result.last, last.b == lo, last.thread == thread,
               abs(last.inner.y-a.x) < 1e-9, abs(last.outer.y-b.x) < 1e-9,
               abs((last.inner.y-last.inner.x)/(last.b-last.a)-inside.slope) < 1e-9,
               abs((last.outer.y-last.outer.x)/(last.b-last.a)-outside.slope) < 1e-9 {
                result[result.count-1] = Band(a:last.a,b:hi,inner:[last.inner.x,a.y],
                                             outer:[last.outer.x,b.y],thread:thread)
            } else {
                result.append(Band(a:lo,b:hi,inner:a,outer:b,thread:thread))
            }
        }
        return result
    }
}

private extension FactoryStock.Shell {
    typealias Point = FactoryStock.Point
    typealias Vertex = FactoryStock.Vertex
    typealias Band = FactoryStock.Band

    struct Ray {
        let t: Double
        let v: Point
        init(_ t: Double) {
            self.t = t
            let angle = t == 1 ? 0 : 2*Double.pi*t
            v = [cos(angle),sin(angle),0]
        }
        func point(_ z: Double, _ r: Double) -> Point { [r*v.x,r*v.y,z] }
        func wall(_ z: Double, _ r: Double, _ slope: Double, _ pitch: Double = 0, inward: Bool = false) -> Vertex {
            let spin = pitch == 0 ? 0 : -pitch*slope/(2 * .pi * r)
            let n = Point(v.x+v.y*spin, v.y-v.x*spin, -slope)
            return Vertex(position:point(z,r), normal:simd_normalize(inward ? -n : n))
        }
    }

    mutating func revolve(radius: Double, length: Double, cuts: [FactoryStock.Cut], sectors: Int, draw: Bool) throws -> Double {
        let bands = try FactoryStock.bands(radius,length,cuts)
        let volume = bands.reduce(0.0) { $0+$1.volume }
        guard draw, !bands.isEmpty else { return volume }
        var angles = (0...sectors).map { Double($0)/Double(sectors) }
        for land in bands {
            guard let thread = land.thread, let pitch = thread.pitch else { continue }
            // Include the exact intersections of each helical edge and shoulder.
            for z in [land.a,land.b] {
                for edge in Self.profile.dropLast() {
                    let t = (z-thread.start.z)/pitch-edge.x
                    let fraction = t-floor(t)
                    if !angles.contains(where: { abs($0-fraction) < 1e-10 }) { angles.append(fraction) }
                }
            }
        }
        let rays = angles.sorted().map(Ray.init)
        for (a,b) in zip(rays,rays.dropFirst()) {
            try Task.checkCancellation()
            var previous: Band?
            for land in bands {
                if let prior = previous, prior.b != land.a {
                    cap(prior,nil,a,b)
                    previous = nil
                }
                cap(previous,land,a,b)
                let slope = (land.inner.y-land.inner.x)/(land.b-land.a)
                if max(land.inner.x,land.inner.y) > 0 {
                    quad(a.wall(land.a,land.inner.x,slope,inward:true), b.wall(land.a,land.inner.x,slope,inward:true),
                         b.wall(land.b,land.inner.y,slope,inward:true), a.wall(land.b,land.inner.y,slope,inward:true))
                }
                if let t = land.thread, let pitch = t.pitch, let depth = t.depth {
                    helical(land,a,b,pitch,depth,t.start.z)
                    try checkSize()
                } else {
                    let slope = (land.outer.y-land.outer.x)/(land.b-land.a)
                    quad(a.wall(land.a,land.outer.x,slope), b.wall(land.a,land.outer.x,slope),
                         b.wall(land.b,land.outer.y,slope), a.wall(land.b,land.outer.y,slope))
                }
                previous = land
            }
            cap(previous,nil,a,b)
            try checkSize()
        }
        return volume
    }

    static let profile: [SIMD2<Double>] = [[-0.0625,1],[0.0625,1],[0.4375,0],[0.5625,0],[0.9375,1]]

    /// Sweep the four flanks of each turn. Clip the axial run at both ends
    /// for each individual ray, even when a thread is only partway across.
    mutating func helical(_ land: Band, _ a: Ray, _ b: Ray, _ pitch: Double, _ depth: Double, _ start: Double) {
        let low = Int(floor((land.a-start)/pitch))-2
        let high = Int(ceil((land.b-start)/pitch))+1
        for k in low...high {
            let za = start + (a.t+Double(k))*pitch, zb = start + (b.t+Double(k))*pitch
            for i in 0..<4 {
                let f = Self.profile[i], g = Self.profile[i+1]
                if zb+g.x*pitch <= land.a || za+f.x*pitch >= land.b { continue }
                let slope = (f.y-g.y)*depth/((g.x-f.x)*pitch)
                func wall(_ ray: Ray, _ base: Double, _ offset: Double) -> Vertex {
                    let z = min(land.b,max(land.a,base+offset*pitch))
                    let r = land.outer.x-depth*f.y + slope*(z-base-f.x*pitch)
                    return ray.wall(z,r,slope,pitch)
                }
                quad(wall(a,za,f.x),wall(b,zb,f.x),wall(b,zb,g.x),wall(a,za,g.x))
            }
        }
    }

    mutating func cap(_ below: Band?, _ above: Band?, _ a: Ray, _ b: Ray) {
        let z = below?.b ?? above?.a ?? 0
        func range(_ land: Band?, _ i: Int, _ ray: Ray) -> SIMD2<Double> {
            guard let land else { return .zero }
            var hi = land.outer[i]
            if let t = land.thread, let pitch = t.pitch, let depth = t.depth {
                let phase = abs(((z-t.start.z)/pitch-ray.t).remainder(dividingBy:1))
                hi -= depth*min(1,max(0,(0.4375-phase)/0.375))
            }
            return [land.inner[i],hi]
        }
        let u = range(below,1,a),v = range(below,1,b),s = range(above,0,a),t = range(above,0,b)
        func face(_ x: SIMD2<Double>,_ y: SIMD2<Double>,_ dir: Double) {
            if x.y-x.x < 1e-9 && y.y-y.x < 1e-9 { return }
            quad(a.point(z,x.x),b.point(z,y.x),b.point(z,max(y.x,y.y)),a.point(z,max(x.x,x.y)),[0,0,dir])
        }
        face([u.x,min(u.y,s.x)],[v.x,min(v.y,t.x)],1)
        face([max(u.x,s.y),u.y],[max(v.x,t.y),v.y],1)
        face([s.x,min(s.y,u.x)],[t.x,min(t.y,v.x)],-1)
        face([max(s.x,u.y),s.y],[max(t.x,v.y),t.y],-1)
    }
}

private extension FactoryStock.Shell {
    struct Plane {
        let p, normal: Point
        func distance(_ point: Point) -> Double { simd_dot(normal,point-p) }
    }

    /// Boundary of the stock on a tool face, in local face coordinates.
    struct Span {
        let x,y,slope,end: Double
        init(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
            x = min(x0,x1); end = max(x0,x1)
            y = x0 < x1 ? y0 : y1
            slope = x0 == x1 ? 0 : (y1-y0)/(x1-x0)
        }
        func at(_ u: Double) -> Double { y+slope*(u-x) }
    }

    /// Sort intersections along each strip. A pair bounds a solid interval,
    /// including islands and blind holes inside earlier cutter sweeps.
    static func fill(_ lines: [Span], body: (Double,Double,Span,Span?) -> Void) throws {
        guard !lines.isEmpty else { return }
        let sorted = lines.sorted { $0.x < $1.x }
        let stops = Set(lines.flatMap { [$0.x,$0.end] }).sorted()
        var active = [Span](), cursor = 0, strips = 0
        for (a,b) in zip(stops,stops.dropFirst()) where b-a > 1e-9 {
            let middle = (a+b)/2
            active.removeAll { $0.end <= middle }
            while cursor < sorted.count, sorted[cursor].x < middle {
                if sorted[cursor].end > middle { active.append(sorted[cursor]) }
                cursor += 1
            }
            active.sort { $0.at(middle) > $1.at(middle) }
            strips += (active.count+1)/2
            guard strips <= 250_000 else {
                throw ModelInputError("Use fewer machining passes or lower the stock display resolution.")
            }
            for i in stride(from: 0, to: active.count, by: 2) {
                body(a,b,active[i],i+1 < active.count ? active[i+1] : nil)
            }
        }
    }

    mutating func append(_ polygon: [Vertex]) {
        guard polygon.count >= 3 else { return }
        let n = UInt32(vertices.count)
        vertices.append(contentsOf: polygon)
        for i in 2..<polygon.count { triangle(n,n+UInt32(i-1),n+UInt32(i)) }
    }

    /// Intersect the candidate polygon with one halfspace and keep the
    /// rejected material on the old surface. Interpolate the original normals.
    mutating func split(_ polygon: [Vertex], _ plane: Plane) -> [Vertex] {
        guard var prev = polygon.last else { return [] }
        var last = plane.distance(prev.position)
        var inside = [Vertex](), outside = [Vertex]()
        for v in polygon {
            let d = plane.distance(v.position)
            if (last > 1e-10 && d < -1e-10) || (last < -1e-10 && d > 1e-10) {
                let t = last/(last-d)
                let normal = simd_normalize(prev.normal + (v.normal-prev.normal)*t)
                let p = Vertex(position:prev.position + (v.position-prev.position)*t,normal:normal)
                inside.append(p); outside.append(p)
            }
            if d >= -1e-10 { inside.append(v) }
            if d <= 1e-10 { outside.append(v) }
            prev = v; last = d
        }
        append(outside)
        return inside
    }

    /// Sweep a cylindrical cutter from A to the current tip. A slot is the
    /// exact convex hull of the two faceted end circles. Only faces entering
    /// this prism are clipped. Close exposed side walls before filling the floor.
    mutating func subtract(_ cut: FactoryStock.Cut, sectors: Int) throws {
        let floor = cut.end.z <= 0 ? -1 : cut.end.z
        let p = Point(cut.start.x,cut.start.y,floor)
        let end = Point(cut.end.x,cut.end.y,floor)
        // Very early in a stroke the round-off at a cutter's rim can exceed
        // the programmed movement. Use one end circle until the sides separate.
        let q = simd_distance(p,end) < 1e-8 ? p : end
        let count = max(12,sectors + sectors%2)
        let r = cut.radius
        let dir = p == q ? 0 : atan2(q.y-p.y,q.x-p.x) + .pi/2
        var ring = [Point](), axes = [Point]()
        for i in 0...(p == q ? count-1 : count) {
            let angle = dir+Double(i)*2 * .pi/Double(count)
            let u = Point(cos(angle),sin(angle),0)
            if i <= count/2 {
                ring.append(p+r*u); axes.append(-u)
                if p == q || i < count/2 { continue }
            }
            ring.append(q+r*u); axes.append(-u)
        }
        ring.append(ring[0]); axes.append(axes[0])
        let up = Point(0,0,1)
        var planes = [Plane](), along = [Point]()
        for i in 0..<ring.count-1 {
            let tangent = simd_normalize(ring[i+1]-ring[i])
            planes.append(Plane(p:ring[i],normal:simd_cross(up,tangent)))
            along.append(tangent)
        }
        let floorPlane = Plane(p:p,normal:up)
        let lower = simd_min(p,q)-Point(r,r,0), upper = simd_max(p,q)+Point(r,r,0)
        var sides = planes.map { _ in [Span]() }, bottom = [Span]()
        var result = Self()
        result.vertices.reserveCapacity(vertices.count)
        result.indices.reserveCapacity(indices.count)
        var affected = false
        for i in stride(from: 0, to: indices.count, by: 3) {
            if i.isMultiple(of:3072) {
                try Task.checkCancellation()
                try result.checkSize()
            }
            let a = vertices[Int(indices[i])], b = vertices[Int(indices[i+1])], c = vertices[Int(indices[i+2])]
            let lo = simd_min(a.position,simd_min(b.position,c.position))
            let hi = simd_max(a.position,simd_max(b.position,c.position))
            if hi.z <= floor+1e-10 || hi.x <= lower.x || hi.y <= lower.y || lo.x >= upper.x || lo.y >= upper.y ||
                planes.contains(where: { max($0.distance(a.position),$0.distance(b.position),$0.distance(c.position)) <= 1e-10 }) {
                let n = UInt32(result.vertices.count)
                result.vertices.append(a); result.vertices.append(b); result.vertices.append(c)
                result.indices.append(n); result.indices.append(n+1); result.indices.append(n+2)
                continue
            }
            var poly = [a,b,c]
            if lo.z < floor-1e-10 { poly = result.split(poly,floorPlane) }
            for plane in planes {
                if poly.contains(where: { plane.distance($0.position) < -1e-10 }) {
                    poly = result.split(poly,plane)
                    if poly.count < 3 { break }
                }
            }
            try result.checkSize()
            guard poly.count >= 3 else { continue }
            affected = true
            var prev = poly[poly.count-1].position
            for v in poly {
                let x = prev, y = v.position
                prev = y
                if abs(x.z-floor) < 1e-8 && abs(y.z-floor) < 1e-8 {
                    bottom.append(Span(x.x,x.y,y.x,y.y))
                }
                for j in planes.indices where abs(planes[j].distance(x)) < 1e-8 && abs(planes[j].distance(y)) < 1e-8 {
                    let s = simd_dot(x-ring[j],along[j]), t = simd_dot(y-ring[j],along[j])
                    if abs(s-t) > 1e-9 { sides[j].append(Span(s,x.z,t,y.z)) }
                }
            }
        }
        guard affected else { return }
        for j in planes.indices {
            let start = ring[j], tangent = along[j]
            let length = simd_length(ring[j+1]-start)
            func onSide(_ u: Double, _ z: Double) -> Vertex {
                let w = max(0,min(1,u/length))
                let normal = simd_normalize(axes[j]+(axes[j+1]-axes[j])*w)
                return Vertex(position:start + tangent*u + up*(z-floor),normal:normal)
            }
            try Self.fill(sides[j]) { a,b,hi,lo in
                let left = onSide(a,lo?.at(a) ?? floor), right = onSide(b,lo?.at(b) ?? floor)
                result.quad(left,right,onSide(b,hi.at(b)),onSide(a,hi.at(a)))
                if lo == nil {
                    let x = left.position, y = right.position
                    bottom.append(Span(x.x,x.y,y.x,y.y))
                }
            }
            try result.checkSize()
        }
        try Self.fill(bottom) { a,b,hi,lo in
            guard let lo else { return }
            result.quad([a,lo.at(a),floor],[b,lo.at(b),floor],[b,hi.at(b),floor],[a,hi.at(a),floor],up)
        }
        try result.checkSize()
        self = result
    }
}

extension FactoryStock {
    func plainLands(after cuts: [Cut]) throws -> [(start:Double,end:Double,radius:Double)] {
        guard let diameter, cuts.allSatisfy({ $0.kind != .mill && $0.kind != .drill }) else {
            throw ModelInputError("Flat contact checks need a turned profile. Split the study before milling.")
        }
        var profile = cuts
        if let d = insideDiameter { profile.append(.init(kind:.bore,start:[d/2,0,length],end:[d/2,0,0])) }
        var result = [(start:Double,end:Double,radius:Double)]()
        for b in try Self.bands(diameter/2,length,profile) where b.thread == nil && b.outer.x == b.outer.y {
            if let last = result.last, last.end == b.a, last.radius == b.outer.x {
                result[result.count-1].end = b.b
            } else { result.append((b.a,b.b,b.outer.x)) }
        }
        return result
    }
}

extension FactoryStock {
    // MOD-111/112. Use the same meridian breakpoints as playback. A full
    // crest is conservative at a thread, while the root controls minimum wall.
    fileprivate func sections(_ cuts: [Cut]) throws -> [Band] {
        guard let diameter else { return [] }
        var axial = cuts.filter { $0.kind != .mill && $0.kind != .drill }
        if let id = insideDiameter {
            axial.append(.init(kind:.bore,start:[id/2,0,length],end:[id/2,0,0]))
        }
        return try Self.bands(diameter/2,length,axial)
    }

    fileprivate struct Region {
        var solid: Solid
        let bottom, top: Double
        let outer, inner: Double
    }

    fileprivate func remainingSolids(_ cuts: [Cut], bands: [Band], frame: SketchFrame, geometry: GeometryService) async throws -> [Region] {
        var result = [Region]()
        if let w = width, let d = depth {
            let corners: [Point2] = [[-w/2,-d/2],[w/2,-d/2],[w/2,d/2],[-w/2,d/2]]
            let edges = corners.indices.map { SketchEntity(.line(corners[$0],corners[($0+1)%4])) }
            result = try await geometry.extrude(.init(entities:edges),frame:frame,distance:length).map {
                Region(solid:$0.solid,bottom:0,top:length,outer:simd_length(Point2(w,d))/2,inner:0)
            }
        } else {
            let sectionFrame = SketchFrame(origin:frame.origin,xDirection:frame.xDirection,yDirection:frame.normal)
            for band in bands {
                try Task.checkCancellation()
                let p: [Point2] = [[band.inner.x,band.a],[band.outer.x,band.a],
                                   [band.outer.y,band.b],[band.inner.y,band.b]]
                let edges = p.indices.compactMap { i -> SketchEntity? in
                    let q = p[(i+1)%4]
                    return p[i] == q ? nil : SketchEntity(.line(p[i],q))
                }
                let solids = try await geometry.revolve(.init(entities:edges),frame:sectionFrame,axis:(.zero,[0,length]),
                                                        angle:2 * .pi,mode:.newBody,outputs:[])
                guard solids.count == 1 else { throw ModelInputError("Could not reconstruct the turned section.") }
                result.append(Region(solid:solids[0].solid,bottom:band.a,top:band.b,
                                     outer:band.outer.max(),inner:band.inner.min()))
            }
        }
        for c in cuts where (c.kind == .mill || c.kind == .drill) && c.end.z < length {
            let a = Point2(c.start.x,c.start.y), b = Point2(c.end.x,c.end.y)
            let r = c.radius
            let edges: [SketchEntity]
            if a == b {
                edges = [SketchEntity(.circle(center:a,radius:r))]
            } else {
                let angle = atan2(b.y-a.y,b.x-a.x) - Double.pi/2
                let n = Point2(cos(angle),sin(angle))*r
                edges = [SketchEntity(.line(a+n,b+n)),SketchEntity(.arc(center:b,radius:r,startAngle:angle,sweep:.pi)),
                         SketchEntity(.line(b-n,a-n)),SketchEntity(.arc(center:a,radius:r,startAngle:angle + .pi,sweep:.pi))]
            }
            let tool = try await geometry.extrude(.init(entities:edges),frame:frame,start:c.end.z,
                                                  distance:length-c.end.z+1)
            guard tool.count == 1 else { throw ModelInputError("Could not construct the milling envelope.") }
            var kept = [Region]()
            for var region in result {
                try Task.checkCancellation()
                let solid = region.solid
                let overlap = try await geometry.clearance(between:solid,and:tool[0].solid,includeOverlapMesh:false)
                if overlap.overlapVolume <= 1e-9 { kept.append(region); continue }
                let volume = try await geometry.properties(of:solid).volume
                if volume-overlap.overlapVolume > 1e-9 {
                    do {
                        region.solid = try await geometry.cut(solid,with:[tool[0].solid])
                        kept.append(region)
                    } catch let failure as GeometryFailure where failure.kind == .multipleResults {
                        for lump in try await geometry.cutLumps(solid,with:tool[0].solid) {
                            region.solid = lump
                            kept.append(region)
                        }
                    }
                }
            }
            result = kept
        }
        return result
    }
}

extension FactoryProgram {
    public struct StockCheck: Encodable, Sendable {
        public struct Hit: Encodable, Sendable {
            public let body: CADID
            public let seconds, distanceMM, overlapMM3: Double
        }
        public var hits = [Hit]()
        public var poses = 0, probes = 0
        public var threadedEnvelope = false
        public var sampledSeconds = [Double]()
    }

    /// Reuse only identical stock and hardware poses within this request.
    /// Raw-blank contact allowances never apply to remaining material.
    public func stockContacts(_ schedule: Schedule, bodies: [EvaluatedBody], selected: Set<CADID>,
                              from: Double, to: Double, samples: Int, clearance: Double,
                              using geometry: GeometryService) async throws -> StockCheck {
        guard (0...schedule.seconds+1e-8).contains(from), to >= from, to <= schedule.seconds+1e-8,
              (1...65).contains(samples), (from == to) == (samples == 1), (0...1000).contains(clearance),
              !selected.contains(body), selected.isSubset(of:Set(bodies.map(\.id))) else {
            throw ModelInputError("Pick other active bodies and a cycle time, or a range with 2–65 samples.")
        }
        let targets = bodies.filter { $0.id != body && (selected.isEmpty || selected.contains($0.id)) }
        guard !targets.isEmpty else { throw ModelInputError("Choose hardware to compare with the stock.") }
        let machine = schedule.machine
        let groups = machine.links + machine.slides.map(\.bodies) + machine.loads.map(\.bodies)
        var owners = [CADID:Int]()
        for (i,group) in groups.enumerated() { for id in group { owners[id] = i } }
        var report = StockCheck()
        let axes = basis, margin = clearance + 1e-6
        let center = origin + axes.columns.2 * (blank.length/2)
        let radius = simd_length(dimensions)/2 + margin
        var previous: (work: AssemblyRigidPose, cuts: [FactoryStock.Cut])?
        var stock: [FactoryStock.Region]?
        var checked = [CADID:(pose:AssemblyRigidPose,gap:Double,overlap:Double)]()
        for index in 0..<samples {
            try Task.checkCancellation()
            let time = index == samples-1 ? to : from + (to-from)*Double(index)/Double(samples-1)
            let cuts = try activeCuts(schedule,at:time)
            let frame = try machine.frame(at:min(time,schedule.seconds))
            guard frame.seconds >= time-1e-7 else { throw ModelInputError("The machine is waiting for an input.") }
            let poses = frame.transforms + frame.workpieces
            func pose(_ id: CADID) -> AssemblyRigidPose {
                owners[id].map { poses[$0] } ?? .identity
            }
            let work = pose(body)
            if previous?.work.exactlyMatches(work) != true || previous?.cuts != cuts {
                previous = (work,cuts)
                stock = nil
                checked.removeAll(keepingCapacity:true)
            }
            if cuts.contains(where:{ $0.kind == .thread }) { report.threadedEnvelope = true }
            // Validate the profile even if all hardware is outside the blank.
            let bands = stock == nil ? try blank.sections(cuts) : []
            let worldCenter = work.point(center)
            let plane = SketchFrame(origin:work.point(origin),xDirection:work.rotation.act(axes.columns.0),
                                    yDirection:work.rotation.act(axes.columns.1))
            let toStock = simd_double3x3(plane.xDirection,plane.yDirection,plane.normal).transpose
            report.sampledSeconds.append(time)
            report.poses += 1
            for target in targets {
                let box = target.scene.properties, p = pose(target.id)
                let local = p.inverse.point(worldCenter)
                if simd_distance(local,simd_clamp(local,box.minimum,box.maximum)) > radius { continue }
                try Task.checkCancellation()
                if checked[target.id]?.pose.exactlyMatches(p) != true {
                    // Project the whole target box into spindle space. Turning,
                    // milling and drilling can only shrink these band envelopes.
                    let c = toStock * (p.point((box.minimum+box.maximum)/2) - plane.origin)
                    let half = (box.maximum-box.minimum)/2
                    let m = (toStock * simd_double3x3(p.rotation)).columns
                    let extent = simd_abs(m.0)*half.x + simd_abs(m.1)*half.y + simd_abs(m.2)*half.z
                    let xy = Point2(abs(c.x),abs(c.y)), h = Point2(extent.x,extent.y)
                    let near = simd_length(simd_max(.zero,xy-h)) - margin
                    let far = simd_length(xy+h) + margin
                    if stock == nil {
                        stock = try await blank.remainingSolids(cuts,bands:bands,frame:plane,geometry:geometry)
                    }
                    let candidates = (stock ?? []).filter { band in
                        c.z+extent.z+margin >= band.bottom && c.z-extent.z-margin <= band.top &&
                            near <= band.outer && far >= band.inner
                    }
                    guard !candidates.isEmpty else { continue }
                    let raw = target.scene.solid
                    let part = p.isIdentity ? raw : try await geometry.transform(raw,by:p.editableTransform)
                    var gap = Double.infinity, overlap = 0.0
                    for band in candidates {
                        guard report.probes < 16384 else { throw ModelInputError("Narrow the hardware selection or reduce the sample count.") }
                        let hit = try await geometry.clearance(between:part,and:band.solid,includeOverlapMesh:false)
                        gap = min(gap,hit.distance)
                        overlap += hit.overlapVolume
                        report.probes += 1
                    }
                    checked[target.id] = (p,gap,overlap)
                }
                if let hit = checked[target.id], hit.gap <= margin || hit.overlap > 1e-7 {
                    report.hits.append(.init(body:target.id,seconds:time,distanceMM:hit.gap,overlapMM3:hit.overlap))
                }
            }
        }
        return report
    }
}
