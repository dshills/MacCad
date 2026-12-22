import Foundation
import MacCadSketch
import simd

/// MOD-95. The spindle runs along +X from origin. Measured from the free end,
/// each successive pass is shorter and deeper. The tool approaches from -Y.
public struct ToolroomTurning: Codable, Equatable, Sendable {
    public typealias V = SIMD3<Double>
    public struct Step: Codable, Equatable, Sendable {
        public var end, radius: Double
        public init(end: Double, radius: Double) { self.end = end; self.radius = radius }
    }
    public var stock: CADID
    public var tools, obstacles: [CADID]
    public var origin, tip: V
    public var radius, length, feed, pitch, threadLength: Double
    public var steps: [Step]

    public init(stock: CADID, tools: [CADID], obstacles: [CADID], origin: V, tip: V,
                radius: Double, length: Double, feed: Double, pitch: Double, threadLength: Double, steps: [Step]) {
        self.stock = stock; self.tools = tools; self.obstacles = obstacles
        self.origin = origin; self.tip = tip; self.radius = radius; self.length = length
        self.feed = feed; self.pitch = pitch; self.threadLength = threadLength; self.steps = steps
    }

    public func validate(members: Set<CADID>) throws {
        let ids = [stock] + tools + obstacles
        guard (1...32).contains(tools.count), (1...512).contains(obstacles.count),
              Set(ids).count == ids.count, ids.allSatisfy(members.contains) else {
            throw ModelInputError("Select separate stock, 1–32 tool bodies and 1–512 fixture bodies.")
        }
        try validatePath()
    }

    private func validatePath() throws {
        guard simd_length(origin) <= 1e7, simd_length(tip) <= 1e7, abs(origin.z - tip.z) < 1e-7,
              (0.01...100_000).contains(radius), (0.01...100_000).contains(length),
              origin.y - tip.y >= radius, (0.001...1_000).contains(feed),
              (1...16).contains(steps.count) else {
            throw ModelInputError("Use cylindrical stock, a tool at spindle height outside its radius and 1–16 turning passes.")
        }
        var previous = Step(end: length, radius: radius)
        for step in steps {
            guard step.end >= 0.001, step.end < previous.end, step.radius >= 0.001, step.radius < previous.radius else {
                throw ModelInputError("Enter shorter passes with decreasing positive radii, starting inside the stock length.")
            }
            previous = step
        }
        guard threadLength >= 0, threadLength <= previous.end,
              pitch >= 0, pitch <= 1_000, threadLength == 0 ||
                (pitch >= 0.01 && threadLength / pitch <= 256 && previous.radius > threadDepth) else {
            throw ModelInputError("Fit up to 256 thread turns on the last land with a positive root radius, or set thread length to zero.")
        }
    }

    public struct Reading: Encodable, Sendable {
        public let fraction: Double
        public let phase: String
        public let tipMM: V
        public let carriageMM, crossMM, spindleTurns, removedMM3, diameterMM, threadLengthMM: Double
        public let threaded: Bool
        fileprivate let lands: [Step]
    }
    // Truncated 60° V-groove in axial section. This is a geometric preview,
    // not a standard thread specification or a controller instruction.
    private var threadDepth: Double { 0.6 * pitch }
    private static let rootWidth = 0.125, flankWidth = 0.6 / sqrt(3.0)
    private var passCount: Int { steps.count + (threadLength > 0 ? 1 : 0) }
    private var threadStartTurns: Double { steps.reduce(0) { $0 + $1.end / feed } }

    /// Replay directly from the authored blank. Includes the return, approach,
    /// infeed and retraction legs so the insert never teleports between lands.
    public func reading(at fraction: Double) throws -> Reading {
        try validatePath()
        guard (0...1).contains(fraction) else { throw ModelInputError("Choose a cut position from zero to one.") }
        // Fractions at authored stations round-trip through division by
        // passCount. Snap back before clipping to avoid a sub-ulp cut strip
        // at the first frame of a pass, or a stale pass at a handover.
        let raw = fraction * Double(passCount)
        let time = abs(raw - raw.rounded()) < 1e-12 ? raw.rounded() : raw
        let pass = min(Int(time), passCount - 1)
        let progress = time - Double(pass)
        let local = [0.1, 0.2, 0.9].first { abs(progress - $0) < 1e-12 } ?? progress
        let threaded = pass == steps.count
        var lands = Array(steps.prefix(pass))
        let prior = lands.last?.radius ?? radius
        let goal = threaded ? prior - threadDepth : steps[pass].radius
        let start = origin.x + length
        let approach = pass == 0 ? tip.x : start - steps[pass-1].end
        let advance = min(1, max(0, (local - 0.2) / 0.7))
        let distance = (threaded ? threadLength : steps[pass].end) * advance
        let x = approach + (start - approach) * min(1, local * 10) - distance
        let cross = (origin.y - goal - tip.y) * max(0, min(1, (local - 0.1)*10, (1 - local)*10))
        let point = V(x, tip.y + cross, tip.z)
        let turns = lands.reduce(0) { $0 + $1.end / feed } + distance / (threaded ? pitch : feed)
        let name = threaded ? "Thread" : "Turn \(pass+1)"
        let phase = local < 0.1 ? "Approach" : local < 0.2 ? "Infeed" : local < 0.9 ? name : "Retract"
        if !threaded && distance > 0 { lands.append(.init(end:distance, radius:goal)) }

        var area = 0.0, r = radius
        for land in lands {
            area += (r*r - land.radius*land.radius) * land.end
            r = land.radius
        }
        // Integrate r² over the root and the two linear flanks. The integral
        // over a revolution is phase-independent, even for a partial turn.
        if threaded {
            let d = threadDepth
            area += distance * d * (2*r*(Self.rootWidth + Self.flankWidth) -
                                     d*(Self.rootWidth + 2*Self.flankWidth/3))
        }
        return Reading(fraction:fraction, phase:phase, tipMM:point, carriageMM:tip.x-x,
                       crossMM:cross, spindleTurns:turns, removedMM3:.pi*area,
                       diameterMM:r*2, threadLengthMM:threaded ? distance : 0, threaded:threaded, lands:lands)
    }

    public func sampleFractions(through fraction: Double, samples: Int) throws -> [Double] {
        guard (1...128).contains(samples), (0...1).contains(fraction) else {
            throw ModelInputError("Choose 1–128 intervals and an end position from zero to one.")
        }
        var points: Set<Double> = [fraction]
        for i in 0..<samples { points.insert(fraction * Double(i) / Double(samples)) }
        for pass in 0..<passCount {
            for key in [0.0, 0.1, 0.2, 0.9] {
                let t = (Double(pass) + key) / Double(passCount)
                if t < fraction { points.insert(t) }
            }
        }
        return points.sorted()
    }
}

// The mesh remains in the billet's original frame. The existing renderer
// rotates it with the spindle, exactly like the untouched stock body.
extension ToolroomTurning {
    public func mesh(at fraction: Double, startTurns: Double = 0) throws -> DisplayMesh {
        let cut = try reading(at: fraction)
        guard abs(startTurns) <= 1e9 else { throw ModelInputError("Use a finite initial spindle phase.") }
        let run = cut.threadLengthMM, threaded = run > 0
        let turns = threaded ? run/pitch : 0
        let offset = (startTurns + (threaded ? threadStartTurns : cut.spindleTurns)).remainder(dividingBy: 1)
        let h = Self.rootWidth/2, f = Self.flankWidth
        let boundaries = [-h-f, -h, h, h+f, 1-h-f]
        // Clip helical bands at the current cut front and free end. Include
        // their intersections in the angular grid so the end triangles meet.
        var angles = (0...96).map { Double($0)/96 }
        if threaded {
            // Include the center of the groove as well. At the current front
            // this gives an exact vertex under the insert at every spindle phase.
            for boundary in boundaries.dropLast() + [0] {
                for end in [0, turns] {
                    let a = boundary - end
                    let t = a - floor(a)
                    if !angles.contains(where: { abs($0 - t) < 1e-10 }) { angles.append(t) }
                }
            }
            angles.sort()
        }
        let rays = angles.map { t -> V in
            let a = ((t == 1 ? 0 : t) - offset)*2*Double.pi
            return [0, -cos(a), -sin(a)]
        }
        let count = rays.count - 1
        let crest = cut.diameterMM / 2
        let depth = threadDepth
        var vertices = [DisplayMesh.Vertex](), triangles = [UInt32]()
        var edges = [DisplayMesh.Edge](), wire = [V]()
        let quads = count * ((Int(ceil(turns)) + 1)*4 + 2*cut.lands.count + 3)
        vertices.reserveCapacity(quads*4); triangles.reserveCapacity(quads*6)
        func point(_ i: Int, _ d: Double, _ r: Double) -> V {
            V(length - d, 0, 0) + r*rays[i]
        }
        func groove(_ i: Int, _ d: Double) -> Double {
            let phase = abs((d/pitch + angles[i]).remainder(dividingBy: 1))
            return crest - depth * min(1, max(0, (h + f - phase)/f))
        }
        func normal(_ ray: V, _ radius: Double, _ slope: Double) -> SIMD3<Float> {
            if slope == 0 { return SIMD3<Float>(ray) }
            let drift = slope * pitch / (2 * .pi * radius)
            return SIMD3<Float>(simd_normalize(ray + V(slope, drift*ray.z, -drift*ray.y)))
        }
        // P and Q are adjacent meridians. A clipped flank or an axial cap
        // sometimes contributes one triangle instead of two.
        func quad(_ p: DisplayMesh.Vertex, _ p1: DisplayMesh.Vertex,
                  _ q: DisplayMesh.Vertex, _ q1: DisplayMesh.Vertex) {
            let first = p.position != p1.position && p1.position != q1.position
            let second = q.position != q1.position && p.position != q.position
            if !first && !second { return }
            let j = UInt32(vertices.count)
            vertices.append(p); vertices.append(p1); vertices.append(q1); vertices.append(q)
            if first { triangles.append(j); triangles.append(j+1); triangles.append(j+2) }
            if second { triangles.append(j); triangles.append(j+2); triangles.append(j+3) }
        }
        func rim(_ d: Double, _ radius: Double, grooveEnd: Bool = false) {
            let first = wire.count
            for i in 0...count { wire.append(point(i, d, grooveEnd ? groove(i,d) : radius)) }
            edges.append(.init(key:UInt32(edges.count+1), points:first..<wire.count, role:.feature,
                               displayIndices:0..<0, isStraight:false, isCircular:!grooveEnd, isSpline:false))
        }
        func shoulder(_ d: Double, _ a: Double, _ b: Double, variable: Bool = false) {
            let n = SIMD3<Float>(a < b ? 1 : -1, 0, 0)
            func v(_ i: Int, _ r: Double) -> DisplayMesh.Vertex {
                .init(position:point(i, d, variable && r > 0 && (d == 0 || r == a) ? groove(i,d) : r), normal:n)
            }
            for i in 0..<count { quad(v(i,a), v(i,b), v(i+1,a), v(i+1,b)) }
        }
        func land(_ d0: Double, _ d1: Double, _ r: Double) {
            guard d1 > d0 else { return }
            func v(_ i:Int, _ d:Double) -> DisplayMesh.Vertex {
                .init(position:point(i,d,r), normal:SIMD3<Float>(rays[i]))
            }
            for i in 0..<count { quad(v(i,d0), v(i,d1), v(i+1,d0), v(i+1,d1)) }
        }
        shoulder(0, 0, crest, variable:threaded)
        rim(0, crest, grooveEnd:threaded)
        if threaded {
            let flank = depth / (pitch * f)
            let slopes = [-flank, 0, flank, 0]
            for turn in -1...Int(ceil(turns))+1 {
                for k in slopes.indices {
                    let slope = slopes[k]
                    func v(_ i: Int, _ d: Double) -> DisplayMesh.Vertex {
                        let r = groove(i,d)
                        return .init(position:point(i,d,r), normal:normal(rays[i],r,slope))
                    }
                    func station(_ i: Int, _ b: Int) -> Double {
                        let d = (Double(turn) + boundaries[b] - angles[i])*pitch
                        return max(0, min(run, d))
                    }
                    for i in 0..<count {
                        let a = station(i,k), b = station(i,k+1)
                        let c = station(i+1,k), e = station(i+1,k+1)
                        if a != b || c != e { quad(v(i,a), v(i,b), v(i+1,c), v(i+1,e)) }
                    }
                }
            }
            shoulder(run, crest-depth, crest, variable:true)
        }
        var distance = run
        for i in cut.lands.indices.reversed() {
            let step = cut.lands[i]
            let larger = i > 0 ? cut.lands[i-1].radius : radius
            land(distance, step.end, step.radius)
            shoulder(step.end, step.radius, larger)
            rim(step.end, step.radius); rim(step.end, larger)
            distance = step.end
        }
        land(distance, length, radius)
        shoulder(length, radius, 0)
        rim(length, radius)
        return DisplayMesh(stock:vertices, indices:triangles, edges:edges, wire:wire, origin:origin)
    }
}

/// MOD-96. Only the configured tool-to-fixture pairs participate. A cutting
/// edge touching the blank and intentional fits inside the holder are excluded.
extension ToolroomTurning {
    public func verifyStock(_ stockBody: EvaluatedBody) throws {
        let p = stockBody.scene.properties
        let volume = Double.pi * radius * radius * length
        guard stockBody.id == stock, AssemblyInterference.hasUsableBounds(p),
              simd_distance(p.minimum, origin + V(0,-radius,-radius)) <= 0.002,
              simd_distance(p.maximum, origin + V(length,radius,radius)) <= 0.002,
              abs(p.volume - volume) < volume * 1e-5 else {
            throw ModelInputError("The billet no longer matches the saved stock. Restore its size and placement or update the turning setup.")
        }
    }

    public func interference(bodies: [EvaluatedBody], poses: [CADID:MotorDrive.Motion],
                             clearanceMM: Double, using geometry: GeometryService) async throws -> AssemblyInterference.Report {
        guard clearanceMM.isFinite, clearanceMM >= 0 else { throw ModelInputError("Enter a nonnegative tool clearance.") }
        typealias Box = (low: V, high: V)
        func transformedBox(_ body: EvaluatedBody) throws -> Box {
            let p = body.scene.properties
            guard AssemblyInterference.hasUsableBounds(p) else { throw ModelInputError("A selected solid has no usable bounds.") }
            guard let motion = poses[body.id] else { return (p.minimum,p.maximum) }
            let rotation = simd_double3x3(simd_quatd(angle:motion.angle, axis:simd_normalize(motion.axis)))
            let center = (p.minimum + p.maximum) / 2
            let half = (p.maximum - p.minimum) / 2
            let placed = rotation * (center-motion.pivot) + motion.pivot + motion.translation
            let extent = simd_abs(rotation[0])*half.x + simd_abs(rotation[1])*half.y + simd_abs(rotation[2])*half.z
            guard simd_length(placed) < 1e10, simd_length(extent) < 1e10 else { throw ModelInputError("Invalid machining pose.") }
            return (placed-extent, placed+extent)
        }

        let moving = Set(tools)
        let fixed = Set(obstacles)
        let cutter = bodies.filter { moving.contains($0.id) }
        let fixtures = bodies.filter { fixed.contains($0.id) }
        guard !fixtures.isEmpty, cutter.count == tools.count, !tools.isEmpty else {
            throw ModelInputError("Check at least one active fixture and the complete tool assembly.")
        }
        // Reject distant parts before allocating exact OCCT placements. Pad for
        // numerical noise. Final clearance always uses the requested distance.
        let envelopes = try cutter.map(transformedBox)
        var requests = cutter
        for body in fixtures {
            let (a,b) = try transformedBox(body)
            if envelopes.contains(where:{ AssemblyInterference.needsProbe($0.low,$0.high,a,b,clearanceMM + 1e-6) }) {
                requests.append(body)
            }
        }
        if requests.count == cutter.count { return .init() }
        let solids = try await geometry.interferencePoses(requests.map { ($0,poses[$0.id]) })
        var stages = [CADID:Int]()
        for id in tools { stages[id] = 0 }
        return try await AssemblyInterference.check(solids:solids, moving:moving,
            gapRule:.init(minimum:clearanceMM,bodyID:nil), verifiedStages:stages, using:geometry)
    }
}
