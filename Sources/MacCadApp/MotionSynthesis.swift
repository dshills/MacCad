import Foundation
import MacCadCore
import MacCadSketch
import simd

/// MOD-69, MOD-72. Match a shape by arclength, or explicitly assign
/// crank phases to target points for a synchronized inverse problem.
enum MotionSynthesis {
    typealias P = SIMD2<Double>

    enum Family: String, CaseIterable, Codable, Sendable {
        case fourBar, crankSlider, sixBar, harmonic
        var title: String {
            switch self {
            case .fourBar: "Four-bar"
            case .crankSlider: "Slider-crank"
            case .sixBar: "Six-bar"
            case .harmonic: "Harmonic"
            }
        }
    }

    enum Objective: String, CaseIterable, Codable, Sendable {
        case accuracy, compact, simplicity, transmission, fabrication
        var title: String {
            switch self {
            case .accuracy: "Closest path"
            case .compact: "Compact"
            case .simplicity: "Fewer links"
            case .transmission: "Transmission angle"
            case .fabrication: "Fabrication"
            }
        }
    }

    struct Request: Codable, Equatable, Sendable {
        var path: [P] = [[-36, 0], [-29, 9], [-13, 15], [7, 16], [27, 11], [36, 1],
                         [30, -6], [14, -10], [-9, -13], [-27, -10]]
        var plane = DatumPlane.xy
        var families: [Family] = [.fourBar, .crankSlider, .sixBar]
        var objective = Objective.accuracy
        var rpm = 12.0
        var samples = 72
        var maxSpanMM = 500.0
        var minTransmissionDegrees = 15.0
        var phasesDegrees: [Double]?
        var minPinMM = 0.0
        var harmonicArms = 4
        var markTrace = false

        static func harmonograph(spiral: Bool) -> Self {
            let phases = (0..<144).map { Double($0) * 2.5 }
            let pts = phases.map { deg -> P in
                let t = (deg + (spiral ? 55 : 22.5)) * .pi / 180
                if spiral {
                    // Ease the reversal at each end of the golden spiral. The two
                    // correction terms reduce overshoot at the outermost point.
                    let a = Double.pi * (1 - cos(t)) + 0.45 * sin(t) * sin(t) + 0.3 * sin(2*t) * sin(t)
                    let radius = 7 * pow((1 + sqrt(5.0)) / 2, 2 * a / .pi)
                    return radius * P(cos(a),sin(a))
                }
                return P(46 * sin(2*t), 34 * sin(3*t + .pi/5))
            }
            return Self(path:pts, families:[.harmonic], samples:144, phasesDegrees:phases, harmonicArms:spiral ? 8 : 4, markTrace:true)
        }
    }

    struct Link: Codable, Sendable {
        let name: String
        let start, end: P
        let fixed: Bool
    }

    struct Frame: Codable, Sendable {
        let degrees: Double
        let target, point, velocity, acceleration: P
        let transmissionDegrees: Double
        /// Ideal speed reduction from the crank handle to the tracer,
        /// for tangential forces. Undefined at zero output velocity.
        let advantage: Double?
        let links: [Link]
    }

    struct Design: Codable, Sendable {
        let family: Family
        let plane: DatumPlane
        let score, rmsErrorMM, maxErrorMM, peakErrorDegrees: Double
        let minTransmissionDegrees, peakSpeedMMs, peakAccelerationMMs2: Double
        let spanMM, crankMM, rpm, driverRatio: Double
        let linkCount: Int
        let minimum, maximum: P
        let frames: [Frame]
        /// Driven open chains have no passive transmission angle.
        var hasPassiveJoints: Bool { family != .harmonic }
        var hingeRatios: [Double]
        var pinDiameterMM: Double
        var stockLengthMM: Double
        var fabricationPenalty: Double
        var markTrace = false
    }

    struct Report: Codable, Sendable {
        let candidates: [Design]
        let diagnostics: [String]
    }

    private static let turn = 2 * Double.pi

    private static func perpendicular(_ p: P) -> P { [-p.y, p.x] }
    private static func cross(_ p: P, _ q: P) -> Double { p.x * q.y - p.y * q.x }

    /// A closed polyline parameterized by cumulative distance. Repeated
    /// input samples (including a repeated endpoint) don't cost a station.
    private struct Loop {
        let points: [P]
        let distances: [Double]
        let length: Double

        init(_ points: [P], phases: [Double]? = nil) {
            self.points = points
            var d = [0.0]
            for i in points.indices {
                d.append(d[i] + simd_distance(points[i], points[(i + 1) % points.count]))
            }
            distances = phases.map { $0 + [360] } ?? d
            length = distances[points.count]
        }

        func station(_ fraction: Double) -> (point: P, index: Double) {
            let d = fraction * length
            var i = 0
            var j = points.count
            while i + 1 < j {
                let mid = (i + j) / 2
                if distances[mid] <= d { i = mid } else { j = mid }
            }
            let f = (d - distances[i]) / max(1e-15, distances[i + 1] - distances[i])
            let v = points[(i + 1) % points.count] - points[i]
            return (points[i] + f * v, Double(i) + f)
        }
    }

    /// Construct each dyad by intersecting two circles. A fixed branch
    /// sign and an acute transmission bound prevent toggle crossings.
    private struct Dyad {
        var rod, rocker: Double
        var ground: P
        var side = 1.0

        func transmission(_ d: Double) -> Double {
            let cosine = (rod * rod + rocker * rocker - d * d) / (2 * rod * rocker)
            return acos(min(1, abs(cosine))) * 180 / .pi
        }

        func end(_ b: P) -> P? {
            let v = ground - b
            let d = simd_length(v)
            guard d > abs(rod - rocker), d < rod + rocker else { return nil }
            let t = (rod * rod - rocker * rocker + d * d) / (2 * d)
            let h = sqrt(max(0, rod * rod - t * t))
            return b + (t * v + (side * h) * perpendicular(v)) / d
        }
    }

    private struct Pose {
        let crankPin, joint, origin, end, tracer: P
        let transmission: Double
    }

    /// All dimensions here are multiples of the crank radius. For the
    /// six-bar, another dyad is hinged to a station on the first coupler.
    private struct Mechanism {
        var family: Family
        var first: Dyad
        var second: Dyad
        var station: Double
        var stylus: P

        var minimumFirst: Double {
            if family == .crankSlider { return acos(1 / first.rod) * 180 / .pi }
            let g = first.ground.x
            return min(first.transmission(g - 1), first.transmission(g + 1))
        }

        func pose(_ theta: Double) -> Pose? {
            let b = P(cos(theta), sin(theta))
            var c: P
            var angle: Double
            if family == .crankSlider {
                c = P(b.x + sqrt(first.rod * first.rod - b.y * b.y), 0)
                angle = acos(abs(b.y) / first.rod) * 180 / .pi
            } else {
                guard let joint = first.end(b) else { return nil }
                c = joint
                angle = first.transmission(simd_distance(first.ground, b))
            }
            var start = b, end = c
            if family == .sixBar {
                start += station * (c - b)
                guard let tip = second.end(start) else { return nil }
                end = tip
                angle = min(angle, second.transmission(simd_distance(start, second.ground)))
            }
            let arm = end - start
            let p = start + stylus.x * arm + stylus.y * perpendicular(arm)
            return Pose(crankPin: b, joint: c, origin: start, end: end, tracer: p, transmission: angle)
        }
    }

    /// Rigidly orient and uniformly scale the matched layout. Reflection
    /// changes the input rotation sense as well as the shape.
    private struct Fit {
        let layout: Mechanism
        let rotation, translation: P
        let direction, phase, minAngle: Double
        var score: Double
        let low, high: P

        var scale: Double { simd_length(rotation) }

        func transform(_ p: P) -> P {
            translation + p.x * rotation + (direction * p.y) * perpendicular(rotation)
        }

        func links(_ p: Pose) -> [Link] {
            func link(_ name: String, _ a: P, _ b: P, fixed: Bool = false) -> Link {
                Link(name: name, start: transform(a), end: transform(b), fixed: fixed)
            }
            let slide = layout.family == .crankSlider
            let g = slide ? P(layout.first.rod + 1.3, 0) : layout.first.ground
            var links = [link(slide ? "Guide" : "Ground", .zero, g, fixed: true),
                         link("Crank", .zero, p.crankPin), link("Coupler", p.crankPin, p.joint)]
            if slide {
                links.append(link("Carriage", p.joint - P(0, 0.22), p.joint + P(0, 0.22)))
            } else {
                links.append(link("Rocker", g, p.joint))
            }
            if layout.family == .sixBar {
                let h = layout.second.ground
                links.append(link("Bridge", g, h, fixed: true))
                links.append(link("Output link", p.origin, p.end))
                links.append(link("Output rocker", h, p.end))
            }
            if simd_distance(p.tracer, p.end) > 0.001 {
                links.append(link("Stylus arm", p.end, p.tracer))
            }
            return links
        }
    }

    private struct Search {
        let request: Request
        let target: Loop
        let offsets: [P]
        let centroid: P
        let variance: Double
        var closureRejected = 0, sizeRejected = 0

        init(_ r: Request) throws {
            guard (2...512).contains(r.path.count),
                  r.path.allSatisfy({ abs($0.x) <= 10_000 && abs($0.y) <= 10_000 }) else {
                throw MCPFailure("Draw 2–512 finite points within ±10000 mm. Two points give a straight return stroke.")
            }
            guard !r.families.isEmpty, Set(r.families).count == r.families.count,
                  (24...360).contains(r.samples), (0.1...6000).contains(r.rpm),
                  (1...10_000).contains(r.maxSpanMM), (1...85).contains(r.minTransmissionDegrees) else {
                throw MCPFailure("Select distinct mechanisms. Use 24–360 steps, 0.1–6000 rpm, 1–10000 mm span and 1–85° minimum transmission.")
            }
            request = r
            guard (0...1000).contains(r.minPinMM), (1...8).contains(r.harmonicArms) else {
                throw MCPFailure("Use 1–8 harmonic arms and a minimum pin diameter between 0 and 1000 mm.")
            }
            if let phases = r.phasesDegrees {
                guard phases.count == r.path.count, phases.first == 0, phases.last! < 360,
                      zip(phases, phases.dropFirst()).allSatisfy({ $0 < $1 }) else {
                    throw MCPFailure("Supply one increasing crank angle per point, starting at 0° and ending before 360°. Repeat positions for dwells.")
                }
            }
            let loop = Loop(r.path, phases:r.phasesDegrees)
            guard Loop(r.path).length >= 1 else { throw MCPFailure("Draw a larger path with at least 1 mm of total travel.") }
            target = loop
            let count = r.phasesDegrees == nil ? 32 : 60
            let stations = (0..<count).map { loop.station(Double($0) / Double(count)).point }
            let center = stations.reduce(P.zero, +) / Double(stations.count)
            centroid = center
            let delta = stations.map { $0 - center }
            offsets = delta
            variance = delta.reduce(0) { $0 + simd_length_squared($1) }
            guard variance > 0.01 else { throw MCPFailure("The path repeats or collapses at the fitting stations. Draw a single cycle.") }
        }

        func penalty(length: Double, pin: Double, links: Int) -> Double {
            let radius = sqrt(variance / Double(offsets.count))
            return 0.015 * length / radius + 0.05 * Double(links) + 0.15 / pin
        }

        func merit(error: Double, span: Double, angle: Double, family: Family, fabrication: Double, links: Int) -> Double {
            let radius = sqrt(variance / Double(offsets.count))
            let normalized = error / radius
            switch request.objective {
            case .accuracy: return normalized
            case .compact: return normalized + 0.04 * span / radius
            case .simplicity: return normalized + 0.12 * Double(max(0, links - 3))
            case .fabrication: return normalized + fabrication
            case .transmission: return normalized + (90 - angle) / 180
            }
        }

        /// Solve planar Procrustes registration without forming a matrix.
        /// For each starting station maximize cross-covariance for both
        /// handedness choices, then recover scale and translation.
        func register(_ loop: Loop) -> (rotation: P, center: P, direction: Double, phase: Double, error: Double)? {
            let count = offsets.count
            let samples = offsets.indices.map { i -> (point:P, index:Double) in
                if request.phasesDegrees != nil {
                    let index = i * loop.points.count / count
                    return (loop.points[index], Double(index))
                }
                return loop.station(Double(i) / Double(count))
            }
            let center = samples.reduce(P.zero) { $0 + $1.point } / Double(count)
            let path = samples.map { $0.point - center }
            let energy = path.reduce(0) { $0 + simd_length_squared($1) }
            guard energy > 0.01 else { return nil }
            var peak = 0.0, direction = 1.0, phase = 0.0
            var best = P.zero
            let paired = path + path
            for j in offsets.indices {
                var row0 = P.zero, row1 = P.zero
                for i in offsets.indices {
                    let u = paired[i + j]
                    row0 += u.x * offsets[i]
                    row1 += u.y * offsets[i]
                }
                for sense in [1.0, -1.0] {
                    let covariance = row0 - sense * perpendicular(row1)
                    let gain = simd_length_squared(covariance)
                    if gain > peak {
                        peak = gain
                        best = covariance
                        direction = sense
                        phase = turn * samples[j].index / Double(loop.points.count)
                    }
                }
            }
            let residual = max(0, variance - peak / energy)
            return (best / energy, center, direction, phase, sqrt(residual / Double(count)))
        }

        mutating func fit(_ m: Mechanism) -> Fit? {
            var angle = m.minimumFirst
            guard angle >= request.minTransmissionDegrees else { closureRejected += 1; return nil }
            let n = m.family == .sixBar ? 120 : (request.phasesDegrees == nil ? 64 : 60)
            var poses = [Pose]()
            poses.reserveCapacity(n)
            for i in 0..<n {
                guard let p = m.pose(turn * Double(i) / Double(n)) else { closureRejected += 1; return nil }
                poses.append(p)
            }
            if m.family == .sixBar {
                // |C'| <= 1 / sin(mu) follows from differentiating constant rod
                // length. A convex combination of B' and C' bounds drive E'.
                // Enlarge both extrema by half a station times that bound so
                // a hidden dead center between samples also disqualifies it.
                let distances = poses.map { simd_distance($0.origin, m.second.ground) }
                let allowance = (1 - m.station + m.station / sin(angle * .pi / 180)) * .pi / Double(n)
                let low = (distances.min() ?? 0) - allowance
                let high = (distances.max() ?? 0) + allowance
                guard low > 0 else { closureRejected += 1; return nil }
                angle = min(angle, m.second.transmission(low), m.second.transmission(high))
                guard angle >= request.minTransmissionDegrees else { closureRejected += 1; return nil }
            }
            guard let reg = register(Loop(poses.map(\.tracer))) else { return nil }
            let scale = simd_length(reg.rotation)
            guard scale >= 0.15, 0.1 * scale >= request.minPinMM else { sizeRejected += 1; return nil }
            let x = reg.rotation
            let y = reg.direction * perpendicular(x)
            let shift = centroid - reg.center.x * x - reg.center.y * y
            var lo = shift, hi = shift
            func include(_ p: P) {
                let q = shift + p.x * x + p.y * y
                lo = simd_min(lo, q)
                hi = simd_max(hi, q)
            }
            if m.family == .crankSlider {
                include([m.first.rod + 1.3, 0])
                include([m.first.rod - 1, 0.22])
                include([m.first.rod - 1, -0.22])
                include([m.first.rod + 1, 0.22])
                include([m.first.rod + 1, -0.22])
            } else {
                include(m.first.ground)
                if m.family == .sixBar { include(m.second.ground) }
            }
            // Include the entire input circle even for a coarse display.
            lo = simd_min(lo, shift - P(repeating: scale))
            hi = simd_max(hi, shift + P(repeating: scale))
            for p in poses {
                include(p.joint)
                include(p.end)
                include(p.tracer)
            }
            let span = (hi - lo).max()
            guard span <= request.maxSpanMM else { sizeRejected += 1; return nil }
            var result = Fit(layout: m, rotation: x, translation: shift, direction: reg.direction, phase: reg.phase,
                             minAngle: angle, score: 0, low: lo, high: hi)
            let count = m.family == .sixBar ? 5 : 3
            let stock = result.links(poses[0]).reduce(0) { $0 + simd_distance($1.start,$1.end) }
            result.score = merit(error: reg.error, span: span, angle: angle, family: m.family,
                                 fabrication: penalty(length:stock, pin:0.1*scale, links:count), links:count)
            return result
        }

        /// A small deterministic multi-start search in normalized dimensions.
        /// The local pattern search changes real link lengths and pen offsets.
        mutating func best(_ family: Family) throws -> Design? {
            closureRejected = 0
            sizeRejected = 0
            if family == .harmonic { return harmonics() }
            var options = [Fit]()
            let starts = family == .crankSlider ? 3 : 6
            for j in 0..<starts {
                try Task.checkCancellation()
                let base = [2.4, 3.2, 4.2, 2.1, 3.5, 5.0][j]
                let rod = [2.2, 3.1, 3.8, 2.6, 3.7, 4.8][j]
                let rocker = [1.8, 2.6, 2.0, 2.9, 1.8, 4.6][j]
                let first = Dyad(rod: rod, rocker: rocker, ground: [base, 0])
                for variant in 0..<(family == .sixBar ? 3 : 1) {
                    let second = Dyad(rod: base * 0.78, rocker: base * 0.8,
                                      ground: [base * 1.12, -base * 0.38], side: variant == 0 ? -1 : 1)
                    for x in [0.0, 0.5, 1.0, 1.4] {
                        for y in [0.0, -0.55, 0.55] {
                            let layout = Mechanism(family: family, first: first, second: second,
                                                   station: variant == 2 ? 0.7 : 0.36, stylus: [x, y])
                            if let fit = fit(layout) { options.append(fit) }
                        }
                    }
                }
            }

            guard !options.isEmpty else { return nil }
            options.sort { $0.score < $1.score }
            var shortlist = Array(options.prefix(3))
            var keys: [WritableKeyPath<Mechanism, Double>] = [\.stylus.x, \.stylus.y, \.first.rod]
            if family != .crankSlider { keys += [\.first.rocker, \.first.ground.x] }
            if family == .sixBar { keys += [\.second.rod, \.second.rocker, \.second.ground.x, \.station] }
            for seed in shortlist {
                var current = seed
                for step in [0.24, 0.12, 0.06, 0.03] {
                    try Task.checkCancellation()
                    for key in keys {
                        let start = current.layout
                        for sign in [-1.0, 1.0] {
                            var m = start
                            m[keyPath: key] += sign * step
                            guard (0.1...0.9).contains(m.station), m.first.rod > 1, m.first.ground.x > 1 else { continue }
                            if let option = fit(m), option.score < current.score { current = option }
                        }
                    }
                }
                shortlist.append(current)
            }
            return shortlist.compactMap(design).min { $0.score < $1.score }
        }

        /// A planar chain is a sum of rotating vectors. Complex Fourier
        /// coefficients give link lengths and their rest angles directly.
        /// The next hinge turns relative to its parent, never in world space.
        func harmonics() -> Design? {
            let n = request.samples
            let omega = request.rpm * turn / 60
            let points = (0..<n).map { target.station(Double($0) / Double(n)).point }
            let center = points.reduce(P.zero,+) / Double(n)
            func rotate(_ p: P, _ angle: Double) -> P {
                cos(angle) * p + sin(angle) * perpendicular(p)
            }
            struct Term {
                let k: Double
                let vector: P
                var arm: Double { simd_length(vector) }
            }
            var terms = [Term]()
            for k in -4...4 where k != 0 {
                var sum = P.zero
                for (i,p) in points.enumerated() {
                    sum += rotate(p-center,-turn * Double(k*i) / Double(n))
                }
                let term = Term(k:Double(k),vector:sum / Double(n))
                if term.arm >= max(0.5,3*request.minPinMM) { terms.append(term) }
            }
            terms.sort { $0.arm > $1.arm }
            var choices = [Design]()
            for count in terms.indices.prefix(request.harmonicArms).map({ $0+1 }) {
                let arms = terms.prefix(count)
                let pin = min(6,arms.last!.arm / 3)
                let stock = arms.reduce(0) { $0 + $1.arm }
                var low = center, high = center
                var frames = [Frame]()
                var speed = 0.0, acceleration = 0.0, sum = 0.0, peak = 0.0, at = 0.0
                for i in points.indices {
                    let angle = turn * Double(i) / Double(n)
                    var pen = center, v = P.zero, a = P.zero
                    var links = [Link]()
                    for (index,term) in arms.enumerated() {
                        let arm = rotate(term.vector,term.k * angle)
                        let rate = term.k * omega
                        links.append(Link(name:"Rotor \(index+1)",start:pen,end:pen+arm,fixed:false))
                        pen += arm
                        v += rate * perpendicular(arm)
                        a -= rate * rate * arm
                        low = simd_min(low,pen)
                        high = simd_max(high,pen)
                    }
                    let error = simd_distance(points[i],pen)
                    let degrees = Double(i) * 360 / Double(n)
                    if error > peak { peak = error; at = degrees }
                    sum += error*error
                    speed = max(speed,simd_length(v))
                    acceleration = max(acceleration,simd_length(a))
                    frames.append(Frame(degrees:degrees,target:points[i],point:pen,velocity:v,acceleration:a,
                                        transmissionDegrees:90,advantage:nil,links:links))
                }
                if let phases = request.phasesDegrees {
                    for (phase, target) in zip(phases,request.path) {
                        let t = phase * .pi / 180
                        let world = arms.reduce(center) { $0 + rotate($1.vector,$1.k * t) }
                        let error = simd_distance(world,target)
                        if error > peak { peak = error; at = phase }
                    }
                }
                let span = (high-low).max()
                guard span <= request.maxSpanMM else { continue }
                let error = sqrt(sum / Double(n))
                let cost = penalty(length:stock,pin:pin,links:count)
                let score = merit(error:error,span:span,angle:90,family:.harmonic,fabrication:cost,links:count)
                let ratios = arms.indices.map { arms[$0].k - ($0 == 0 ? 0 : arms[$0-1].k) }
                choices.append(Design(family:.harmonic,plane:request.plane,score:score,rmsErrorMM:error,
                                      maxErrorMM:peak,peakErrorDegrees:at,minTransmissionDegrees:90,
                                      peakSpeedMMs:speed,peakAccelerationMMs2:acceleration,
                                      spanMM:span,crankMM:terms[0].arm,rpm:request.rpm,driverRatio:ratios[0],
                                      linkCount:count,minimum:low,maximum:high,frames:frames,hingeRatios:ratios,
                                      pinDiameterMM:pin,stockLengthMM:stock,fabricationPenalty:cost,markTrace:request.markTrace))
            }
            return choices.min { $0.score < $1.score }
        }

        func design(_ fit: Fit) -> Design? {
            let n = request.samples
            let m = fit.layout
            let omega = request.rpm * turn / 60
            let delta = 0.0001
            var poses = [Pose](), frames = [Frame]()
            for i in 0..<n {
                guard let p = m.pose(fit.phase + turn * Double(i) / Double(n)) else { return nil }
                poses.append(p)
            }
            let trace = Loop(poses.map(\.tracer))
            var lo = fit.low, hi = fit.high
            var errorSum = 0.0, worst = 0.0, at = 0.0, speed = 0.0, acceleration = 0.0
            for (i,p) in poses.enumerated() {
                let a = turn * Double(i) / Double(n)
                let theta = fit.phase + a
                guard let before = m.pose(theta - delta), let after = m.pose(theta + delta) else { return nil }
                let world = fit.transform(p.tracer)
                let start = fit.transform(before.tracer)
                let end = fit.transform(after.tracer)
                let v = (end - start) * (omega / (2 * delta))
                let acc = ((start - world) + (end - world)) * pow(omega / delta, 2)
                let fraction = request.phasesDegrees == nil ? trace.distances[i] / trace.length : Double(i) / Double(n)
                let targetPoint = target.station(fraction).point
                let error = simd_distance(world, targetPoint)
                let degrees = 360 * Double(i) / Double(n)
                errorSum += error * error
                if error > worst { worst = error; at = degrees }
                let velocity = simd_length(v)
                speed = max(speed, velocity)
                acceleration = max(acceleration, simd_length(acc))
                let advantage = velocity > fit.scale * omega * 1e-7 ? fit.scale * omega / velocity : nil
                let links = fit.links(p)
                for link in links {
                    lo = simd_min(lo, simd_min(link.start, link.end))
                    hi = simd_max(hi, simd_max(link.start, link.end))
                }
                frames.append(.init(degrees: degrees, target: targetPoint, point: world, velocity: v, acceleration: acc,
                                    transmissionDegrees: p.transmission, advantage: advantage, links: links))
            }
            if let phases = request.phasesDegrees {
                for (phase,target) in zip(phases,request.path) {
                    guard let p = m.pose(fit.phase + phase * .pi / 180) else { return nil }
                    let error = simd_distance(fit.transform(p.tracer),target)
                    if error > worst { worst = error; at = phase }
                }
            }
            let span = (hi - lo).max()
            guard span <= request.maxSpanMM else { return nil }
            let error = sqrt(errorSum / Double(n))
            let count = m.family == .sixBar ? 5 : 3
            let stock = frames[0].links.reduce(0) { $0 + simd_distance($1.start,$1.end) }
            let fabrication = penalty(length:stock,pin:0.1*fit.scale,links:count)
            let score = merit(error: error, span: span, angle: fit.minAngle, family:m.family,
                              fabrication:fabrication, links:count)
            return Design(family: m.family, plane: request.plane, score: score, rmsErrorMM: error,
                          maxErrorMM: worst, peakErrorDegrees: at, minTransmissionDegrees: fit.minAngle,
                          peakSpeedMMs: speed, peakAccelerationMMs2: acceleration,
                          spanMM: span, crankMM: fit.scale, rpm: request.rpm, driverRatio: fit.direction,
                          linkCount: count, minimum: lo, maximum: hi, frames: frames,
                          hingeRatios:[fit.direction],pinDiameterMM:0.1*fit.scale,
                          stockLengthMM:stock,fabricationPenalty:fabrication)
        }
    }

    static func analyze(_ request: Request) throws -> Report {
        var engine = try Search(request)
        var designs = [Design](), diagnostics = [String]()
        for family in request.families {
            if let design = try engine.best(family) {
                designs.append(design)
            } else {
                let why = family == .harmonic || request.minPinMM > 0
                    ? "Increase span or reduce the minimum pin diameter. Check the target scale and number of arms."
                    : engine.sizeRejected > 0
                    ? "Increase the span or change the target size. At least one geometry exceeded the envelope or needed a crank below 0.15 mm."
                    : "Relax the minimum transmission angle. The sampled link lengths failed closure or angle limits."
                diagnostics.append("\(family.title) · \(why)")
            }
        }
        return Report(candidates: designs.sorted { $0.score < $1.score }, diagnostics: diagnostics)
    }

    static func search(_ request: Request) throws -> [Design] {
        try analyze(request).candidates
    }
}

extension MotionSynthesis {
    /// Editable link plates, journals and the graph share the same station
    /// coordinates. The trace tip belongs to the final coupler, even when
    /// the requested path happens to end on its journal.
    struct Assembly {
        struct Plate {
            var name: String
            var finish: BodyAppearancePreset
            var contours: [Curve]
            var bottom, depth: Double
            var group: Int?
        }

        let design: Design
        var parts = [Plate]()
        let linkage: [Link]
        let frame: SketchFrame
        let traceGroup: Int
        let slide: Bool
        let six: Bool

        init(_ d: Design) {
            design = d
            frame = SketchFrame(d.plane)
            linkage = d.frames[0].links
            six = d.family == .sixBar
            slide = d.family == .crankSlider
            traceGroup = d.family == .harmonic ? d.linkCount-1 : (six ? 5 : 2)
            let r = d.crankMM
            func capsule(_ a: P, _ b: P, _ radius: Double) -> [Curve] {
                let u = simd_normalize(b - a)
                let v = perpendicular(u) * radius
                let angle = atan2(u.y, u.x)
                return [.line(a - v, b - v), .arc(center: b, radius: radius, startAngle: angle - .pi / 2, sweep: .pi),
                        .line(b + v, a + v), .arc(center: a, radius: radius, startAngle: angle + .pi / 2, sweep: .pi)]
            }
            if d.family == .harmonic {
                let pin = d.pinDiameterMM
                let colors:[BodyAppearancePreset] = [.turnedBrass,.garnetMetallic,.turnedAluminum,.cobaltMetallic]
                func disc(_ name:String,_ center:P,_ radius:Double,_ finish:BodyAppearancePreset,
                          _ z:Double,_ depth:Double,_ member:Int? = nil, bore:Double? = nil) {
                    var profile: [Curve] = [.circle(center:center,radius:radius)]
                    if let bore { profile.append(.circle(center:center,radius:bore)) }
                    parts.append(.init(name:name,finish:finish,contours:profile,bottom:z,depth:depth,group:member))
                }
                let origin = linkage[0].start
                let radius = d.stockLengthMM + 2 * pin
                disc("Plinth",origin,radius,.anodizedBlack,-2*pin,1.5*pin)
                disc("Bezel",origin,radius,.turnedBrass,-0.5*pin,0.24*pin,bore:radius-0.65*pin)
                disc("Dial",origin,radius-0.65*pin,.cobaltMetallic,-0.5*pin,0.1*pin)
                disc("Inner ring",origin,radius-1.25*pin,.turnedBrass,-0.4*pin,0.05*pin,bore:radius-1.4*pin)
                for i in 0..<24 {
                    let t = turn * Double(i) / 24
                    let mark = origin + (radius - 0.95*pin) * P(cos(t),sin(t))
                    disc("Index \(i+1)",mark,i % 3 == 0 ? 0.23*pin : 0.11*pin,.pearlWhite,-0.4*pin,0.08*pin)
                }
                if d.markTrace {
                    // One inlay per distinct sampled tip. Space the dots away
                    // from the axle and each other, including retraced curves.
                    let dot = min(radius * 0.011,0.6*pin)
                    var positions = [P]()
                    let strideBy = (d.frames.count + 179) / 180
                    for frame in d.frames.enumerated() where frame.offset % strideBy == 0 {
                        let p = frame.element.point
                        guard simd_distance(origin,p) > 0.5*pin + dot,
                              positions.allSatisfy({ simd_distance($0,p) > 2.1*dot }) else { continue }
                        positions.append(p)
                        disc("Trace \(frame.offset+1)",p,dot,.polishedGold,-0.4*pin,0.04*pin)
                    }
                }
                for (i,link) in linkage.enumerated() {
                    let z = Double(i) * pin
                    let holes: [Curve] = [link.start,link.end].map { .circle(center:$0,radius:0.55*pin) }
                    parts.append(.init(name:link.name,finish:colors[i%4],
                                       contours:capsule(link.start,link.end,1.18*pin)+holes,
                                       bottom:z,depth:0.72*pin,group:i))
                    let bottom = i == 0 ? -0.4*pin : z-pin
                    disc("Journal \(i+1)",link.start,0.5*pin,.turnedSteel,bottom,z+0.80*pin-bottom,i)
                    disc("Hub \(i+1)",link.start,0.85*pin,.turnedBrass,z+0.8*pin,0.11*pin,i)
                    disc("Screw \(i+1)",link.start,0.43*pin,.anodizedBlack,z+0.91*pin,0.045*pin,i)
                }
                disc("Tracer",linkage.last!.end,0.5*pin,.garnetMetallic,-0.32*pin,
                     (Double(linkage.count)+0.32)*pin,traceGroup)
                return
            }
            func journal(_ p: P) -> Curve { .circle(center: p, radius: 0.055 * r) }
            func plate(_ i: Int, _ finish: BodyAppearancePreset, _ layer: Double, _ bores: [P], extra: [Curve] = []) {
                let link = linkage[i]
                let curves = capsule(link.start, link.end, 0.115 * r) + bores.map(journal) + extra
                parts.append(.init(name: link.name, finish: finish, contours: curves, bottom: layer * 0.2 * r,
                                   depth: 0.14 * r, group: link.fixed ? nil : i))
            }
            func pin(_ name: String, _ p: P, _ group: Int?, _ low: Double, _ high: Double) {
                parts.append(.init(name: name, finish: .turnedSteel, contours: [.circle(center: p, radius: 0.05 * r)],
                                   bottom: low * r, depth: (high - low) * r, group: group))
            }
            let a = linkage[1].start, b = linkage[1].end, c = linkage[2].end, g = linkage[0].end
            if slide {
                let step = simd_normalize(g - a) * r
                let slot = capsule(g - 2.4 * step, g - 0.2 * step, r * 0.06)
                plate(0, .anodizedBlack, 0, [a], extra: slot)
            } else {
                plate(0, .anodizedBlack, 0, [a, g])
            }
            plate(1, .garnetMetallic, 1, [a, b])
            plate(2, .turnedBrass, 2, six ? [b, c, linkage[5].start] : [b, c])
            plate(3, .cobaltMetallic, 1, slide ? [c] : [g, c])
            pin("Drive axle", a, nil, -0.03, 0.37)
            pin("Crank pin", b, 1, 0.17, 0.57)
            pin("Wrist pin", c, 3, slide ? -0.03 : 0.17, six ? 0.57 : 0.77)
            if !slide { pin("Rocker axle", g, nil, six ? -0.23 : -0.03, 0.37) }
            if six {
                let e = linkage[5].start, f = linkage[5].end, h = linkage[4].end
                plate(4, .anodizedBlack, -1, [g, h])
                plate(5, .satinBronze, 3, [e, f])
                plate(6, .cobaltMetallic, 4, [h, f])
                pin("Transfer pin", e, 2, 0.37, 0.77)
                pin("Output pin", f, 6, 0.57, 1.17)
                pin("Fixed journal", h, nil, -0.23, 0.97)
            }
            let base = six ? 1.0 : 0.6
            if let pen = linkage.last, pen.name == "Stylus arm" {
                parts.append(.init(name: pen.name, finish: .pearlWhite,
                                   contours: capsule(pen.start, pen.end, 0.10 * r) + [journal(pen.start)],
                                   bottom: base * r, depth: 0.14 * r, group: traceGroup))
            }
            parts.append(.init(name: "Tracer", finish: .garnetMetallic,
                               contours: [.circle(center: d.frames[0].point, radius: 0.085 * r)],
                               bottom: (base + 0.17) * r, depth: 0.11 * r, group: traceGroup))
        }

        func graph(ids: [CADID]) -> AssemblyMechanism {
            let moving = design.family == .harmonic ? Array(linkage.indices) : (six ? [1,2,3,5,6] : [1,2,3])
            let groups = moving.map { index in
                AssemblyMechanism.Group(name: linkage[index].name,
                                        bodies: parts.indices.filter { parts[$0].group == index }.map { ids[$0] })
            }
            func joint(_ i: Int?, _ j: Int, _ p: P, along: SIMD3<Double>? = nil) -> AssemblyMechanism.Constraint {
                let point = frame.world(p)
                let axis = along ?? frame.normal
                return .init(kind: along == nil ? .hinge : .slider,
                             a: .init(body: i.map { groups[$0].bodies[0] }, point: point, axis: axis),
                             b: .init(body: groups[j].bodies[0], point: point, axis: axis))
            }
            if design.family == .harmonic {
                let joints = linkage.indices.map { joint($0 == 0 ? nil : $0-1,$0,linkage[$0].start) }
                let drivers = design.hingeRatios.enumerated().map { LinkageStudy.Driver(constraint:$0.offset+1,ratio:$0.element) }
                let tip = frame.world(design.frames[0].point) + frame.normal * parts.last!.bottom
                let study = LinkageStudy(drivers:drivers,steps:design.frames.count,
                                         tracer:.init(body:ids.last,point:tip),rpm:design.rpm,inputRadiusMM:design.crankMM)
                return AssemblyMechanism(groups:groups,constraints:joints,study:study)
            }
            var rules = [joint(nil, 0, linkage[1].start), joint(0, 1, linkage[1].end), joint(1, 2, linkage[2].end)]
            if slide {
                let u = simd_normalize(frame.world(linkage[0].end) - frame.world(linkage[0].start))
                rules.append(joint(nil, 2, linkage[2].end, along: u))
            } else {
                rules.append(joint(nil, 2, linkage[3].start))
            }
            if six {
                rules += [joint(1, 3, linkage[5].start), joint(3, 4, linkage[5].end), joint(nil, 4, linkage[6].start)]
            }
            let tip = frame.world(design.frames[0].point) + frame.normal * (parts[parts.count-1].bottom + 0.11 * design.crankMM)
            let study = LinkageStudy(drivers: [.init(constraint: 1, ratio: design.driverRatio)],
                                     steps: design.frames.count, tracer: .init(body: ids.last, point: tip),
                                     rpm: design.rpm, inputRadiusMM: design.crankMM)
            return AssemblyMechanism(groups: groups, constraints: rules, study: study)
        }
    }

    @MainActor static func install(_ design: Design, in doc: SceneDocument, revision: UInt64, preview: Bool) async throws {
        var package = doc.part.package
        guard doc.canStartFeature, package.manifest.features.isEmpty, package.manifest.mechanism == nil else {
            throw MCPFailure("Start a new empty part to build a fitted mechanism.")
        }
        let layout = Assembly(design)
        for plate in layout.parts {
            let draft = SketchDraft(entities: plate.contours.map { SketchEntity($0) })
            let profile = SketchParameters(frame: layout.frame, draft: draft, planeOffset: plate.bottom)
            let sketch = Feature(.sketch(profile), inputs: [.datum(design.plane)], name: plate.name + " profile")
            package.manifest.features += [sketch, Feature(.extrude(.init(distance: plate.depth)),
                                                         inputs: [.profile(sketch.id)], name: plate.name)]
        }
        package = try await PartEvaluator(geometry: doc.geometry).evaluate(package).package
        var ids = [CADID]()
        for (i,plate) in layout.parts.enumerated() {
            let pair = package.manifest.features[i * 2 + 1]
            guard let id = pair.outputs.first?.bodyId, pair.outputs.count == 1,
                  let index = package.manifest.bodies.firstIndex(where: { $0.id == id }) else {
                throw MCPFailure("Could not form \(plate.name). Change the path scale or choose another mechanism.")
            }
            package.manifest.bodies[index] = BodyRecord(id: id, name: plate.name, appearance: plate.finish)
            ids.append(id)
        }
        let mechanism = layout.graph(ids: ids)
        try await Task.detached {
            guard let study = mechanism.study else { throw MCPFailure("Missing linkage study.") }
            let report = try mechanism.run(study)
            if let stop = report.stop { throw MCPFailure(stop) }
        }.value
        package.manifest.mechanism = mechanism
        _ = try await doc.evaluateMCPModel(at: revision, preview: preview) { history in
            let candidate = try await history.prepare(package)
            guard Set(candidate.result.active.keys) == Set(ids),
                  package.manifest.features.allSatisfy({ candidate.result.states[$0.id] == .valid }) else {
                throw MCPFailure("Could not rebuild every link. Check the target size.")
            }
            return candidate
        }
        if !preview { doc.fit() }
    }
}
