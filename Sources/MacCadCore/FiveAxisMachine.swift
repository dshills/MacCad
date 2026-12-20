import Foundation
import simd
import MacCadSketch

/// XYZ head over a trunnion rotating about world X, then table-local Z.
/// Work coordinates are assembly coordinates with both tables at zero.
public struct FiveAxisMachine: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>
    public struct Position: Codable, Equatable, Sendable {
        public var x, y, z, a, c: Double
        public init(x: Double = 0, y: Double = 0, z: Double = 0, a: Double = 0, c: Double = 0) {
            self.x = x; self.y = y; self.z = z; self.a = a; self.c = c
        }
        var translation: Point { .init(x,y,z) }
        public var values: [Double] { [x,y,z,a,c] }
        public static var keys: [WritableKeyPath<Self, Double>] { [\.x, \.y, \.z, \.a, \.c] }
        func mix(_ other: Self, _ t: Double) -> Self {
            var p = self
            for key in Self.keys { p[keyPath: key] += t * (other[keyPath: key] - self[keyPath: key]) }
            return p
        }
    }
    public struct Stop: Codable, Equatable, Sendable {
        public var phase: Double
        public var position: Position
    }
    public struct Solution: Codable, Sendable {
        public var position: Position
        public var tip, workPoint, workDirection: Point
        public var overtravel: [String]
        public var singular: Bool
    }
    public var axes: [Int]
    public var toolTip: Point
    public var lower, upper: Position
    public var path: [Stop]
    /// Tools following an independent exchange linkage at the spindle's home station.
    public var payload: [CADID]?
    public static let letters = ["X","Y","Z","A","C"]
    static let radians = Double.pi / 180

    func validate(_ joints: [CompoundMotion.Joint]) throws {
        guard axes.count == 5, Set(axes).count == 5, axes.allSatisfy(joints.indices.contains),
              simd_length(toolTip) < 1e7 else { throw ModelInputError("Choose five distinct joint indices and a finite tool tip.") }
        let parents: [Int?] = [nil,axes[0],axes[1],nil,axes[3]]
        for i in axes.indices {
            let j = joints[axes[i]]
            let lo = lower.values[i], hi = upper.values[i]
            var unit = Point.zero
            unit[[0,1,2,0,2][i]] = 1
            guard lo <= 0, hi >= 0, lo < hi, hi - lo <= (i < 3 ? 1e6 : i == 3 ? 360 : 1440),
                  j.parent == parents[i], j.linear == (i < 3), simd_normalize(j.axis) == unit, j.ratios == .zero,
                  j.swing == nil, j.track == nil, j.indicator == nil, j.stepDegrees == nil, j.pickup == nil else {
                throw ModelInputError("Check \(Self.letters[i]) travel including home and its positive axis. Use zero-ratio X → Y → Z slides and A → C rotations about X and Z.")
            }
        }
        guard (2...256).contains(path.count), path.first?.phase == 0, path.last?.phase == 360,
              path.first?.position == Position(), path.last?.position == Position(),
              zip(path,path.dropFirst()).allSatisfy({ $0.phase < $1.phase }),
              path.allSatisfy({ overtravel($0.position).isEmpty }) else {
            throw ModelInputError("Give 2–256 increasing stops within travel from home at 0° to home at 360°.")
        }
        if let payload {
            var driven = Set(axes)
            for (i,j) in joints.enumerated() where j.parent.map(driven.contains) == true { driven.insert(i) }
            let independent = Set(joints.indices.filter { !driven.contains($0) }.flatMap { joints[$0].bodies })
            guard Set(payload).count == payload.count, independent.isSuperset(of: payload) else {
                throw ModelInputError("Choose distinct payload bodies on an independent exchange linkage.")
            }
        }
    }

    public func programmed(_ angle: Double) -> Position {
        let r = angle.truncatingRemainder(dividingBy: 360)
        let phase = r < 0 ? r + 360 : r
        for (a,b) in zip(path,path.dropFirst()) where phase <= b.phase {
            let t = (phase - a.phase) / (b.phase - a.phase)
            return a.position.mix(b.position, t*t*(3-2*t))
        }
        return Position()
    }

    public func overtravel(_ p: Position) -> [String] {
        Self.letters.indices.compactMap { i in
            let v = p.values[i]
            return v >= lower.values[i] - 1e-8 && v <= upper.values[i] + 1e-8 ? nil : Self.letters[i]
        }
    }

    private func frame(_ p: Position, _ rig: CompoundMotion) -> (simd_quatd, Point) {
        let a = simd_quatd(angle: p.a * Self.radians, axis: .init(1,0,0))
        let c = simd_quatd(angle: p.c * Self.radians, axis: .init(0,0,1))
        let u = rig.joints[axes[3]].pivot, v = rig.joints[axes[4]].pivot
        return (a*c, u + a.act(v - u - c.act(v)))
    }

    public func forward(_ p: Position, rig: CompoundMotion) -> Solution {
        let (q,t) = frame(p,rig), tip = toolTip + p.translation
        return Solution(position: p, tip: tip, workPoint: q.inverse.act(tip - t),
                        workDirection: q.inverse.act(.init(0,0,1)), overtravel: overtravel(p),
                        singular: abs(sin(p.a * Self.radians)) < 1e-8)
    }

    public func inverse(point: Point, direction: Point, seed: Position, rig: CompoundMotion) throws -> [Solution] {
        guard simd_length(point) < 1e7, (1e-9...1e9).contains(simd_length(direction)), overtravel(seed).isEmpty
        else { throw ModelInputError("Supply a work point, nonzero tool direction toward the spindle and a seed inside travel.") }
        let d = simd_normalize(direction)
        let r = hypot(d.x,d.y)
        let a = atan2(r,d.z) / Self.radians, c = atan2(d.x,d.y) / Self.radians
        func wraps(_ angle: Double, _ lo: Double, _ hi: Double) -> [Double] {
            let values = (-5...5).map { angle + Double($0)*360 }.filter { $0 >= lo - 1e-8 && $0 <= hi + 1e-8 }
            return values.isEmpty ? [angle] : values
        }
        var options = [Solution]()
        for sign in [1.0,-1.0] {
            let spins = r < 1e-12 ? [seed.c] : wraps(sign > 0 ? c : c+180, lower.c, upper.c)
            for tilt in wraps(sign*a, lower.a, upper.a) {
                for spin in spins {
                    if options.contains(where: { abs($0.position.a - tilt) < 1e-9 && abs($0.position.c - spin) < 1e-9 }) { continue }
                    let (q,t) = frame(Position(a: tilt,c: spin),rig)
                    let delta = q.act(point) + t - toolTip
                    options.append(forward(.init(x:delta.x,y:delta.y,z:delta.z,a:tilt,c:spin),rig:rig))
                }
            }
        }
        func cost(_ s: Solution) -> Double {
            zip(s.position.values, seed.values).enumerated().reduce(0.0) { sum, entry in
                let i = entry.offset
                let diff = (entry.element.0 - entry.element.1) / (upper.values[i] - lower.values[i])
                return sum + diff*diff
            }
        }
        return options.sorted { l,r in
            if l.overtravel.count != r.overtravel.count { return l.overtravel.count < r.overtravel.count }
            return cost(l) < cost(r)
        }
    }
}

extension FiveAxisMachine {
    public struct Clearance: Codable, Sendable {
        public var status = "clear"
        public var segments = 0, candidatePairs = 0, exactChecks = 0
        public var pair: [CADID]?
        public var distanceMM: Double?
        public var position: Position?
        public var sweptMinimum, sweptMaximum: Point
    }

    /// Conservative coverage for joint-linear moves (including smoothstep reparameterization).
    /// The exchange linkage and other ancillary channels are parked at their zero inputs.
    public func sweep(_ positions: [Position], rig: CompoundMotion, bodies: [EvaluatedBody],
                      moving: Set<CADID>?, against: Set<CADID>?, gap: Double,
                      geometry: GeometryService, budget: Int = 5000) async throws -> Clearance {
        let members = Set(bodies.map(\.id))
        guard (1...256).contains(positions.count), positions.allSatisfy({ overtravel($0).isEmpty }),
              (0...1e5).contains(gap), rig.machine == self, !rig.hasAlmanac,
              moving.map({ !$0.isEmpty && members.isSuperset(of:$0) }) ?? true,
              against.map({ !$0.isEmpty && members.isSuperset(of:$0) }) ?? true,
              against?.isDisjoint(with: moving ?? []) ?? true else {
            throw ModelInputError("Choose valid poses, nonnegative clearance and distinct assembled bodies on a five-axis rig.")
        }
        var groups = [CADID:Int](), links = [Int]()
        for (i,j) in rig.joints.enumerated() {
            let group = axes.firstIndex(of:i) ?? j.parent.map { links[$0] } ?? -1
            if let pickup = j.pickup, links[pickup.transfer] >= 0 {
                throw ModelInputError("Park the pickup on an independent transfer before checking axis motion.")
            }
            links.append(group)
            for id in j.bodies { groups[id] = group }
        }
        for id in payload ?? [] { groups[id] = 2 }
        let A = rig.joints[axes[3]].pivot, C = rig.joints[axes[4]].pivot
        struct Stock {
            var body: EvaluatedBody
            var group: Int
            var center, extent: Point
            var rA, rC: Double
        }
        let stock: [Stock] = bodies.compactMap { body in
            let g = groups[body.id] ?? -1
            if let moving, let against, !moving.contains(body.id) && !against.contains(body.id) { return nil }
            let p = body.scene.properties
            let mid = (p.minimum+p.maximum)*0.5, half = (p.maximum-p.minimum)*0.5
            let radius = simd_length(half)
            let rC = g == 4 ? simd_distance(mid,C) + radius : 0
            let rA = g == 4 ? simd_distance(C,A) + rC :
                hypot(abs(mid.y-A.y)+half.y,abs(mid.z-A.z)+half.z)
            return Stock(body:body, group:g, center:mid, extent:half, rA:rA, rC:rC)
        }
        let selected = stock.indices.filter { moving?.contains(stock[$0].body.id) ?? (stock[$0].group >= 0 && !(against?.contains(stock[$0].body.id) ?? false)) }
        guard !selected.isEmpty else { throw ModelInputError("Select bodies to check.") }
        let obstacles = stock.indices.filter { i in
            against?.contains(stock[i].body.id) ?? !(moving?.contains(stock[i].body.id) ?? false)
        }
        guard !obstacles.isEmpty else { throw ModelInputError("Select other bodies for clearance.") }
        let inf = Point(repeating: Double.infinity)
        var report = Clearance(sweptMinimum:inf, sweptMaximum: -inf)
        struct Box {
            let lo, hi: Point
            func near(_ b: Box, _ gap: Double) -> Bool {
                simd_reduce_max(simd_max(lo-b.hi, b.lo-hi)) <= gap + 1e-7
            }
        }
        func bound(_ s: Stock, _ delta: Position) -> Double {
            switch s.group {
            case 0: return abs(delta.x)
            case 1: return hypot(delta.x,delta.y)
            case 2: return simd_length(delta.translation)
            case 3,4: return (abs(delta.a)*s.rA + abs(delta.c)*s.rC)*Self.radians
            default: return 0
            }
        }
        func radius(_ p: Position, _ mid: Position) -> Position {
            Position(x:p.x-mid.x,y:p.y-mid.y,z:p.z-mid.z,a:p.a-mid.a,c:p.c-mid.c)
        }
        // At zero auxiliary input the only moving frames are XYZ, A, and A*C.
        // Bound a box about each midpoint first. Split large intervals cheaply
        // before paying for exact B-rep distances between two close boxes.
        func box(_ s: Stock, at p: Position, delta: Position) -> Box {
            if s.group < 3 {
                var offset = p.translation
                var growth = simd_abs(delta.translation)
                for k in (s.group+1)..<3 { offset[k] = 0; growth[k] = 0 }
                return Box(lo: s.center+offset-s.extent-growth, hi: s.center+offset+s.extent+growth)
            }
            var table = p
            if s.group == 3 { table.c = 0 }
            let (rot,t) = frame(table,rig)
            let center = rot.act(s.center)+t
            let matrix = simd_double3x3(rot)
            var size = Point(repeating: bound(s,delta))
            size.x = abs(delta.c) * s.rC * Self.radians
            for k in 0..<3 { size += simd_abs(matrix[k])*s.extent[k] }
            return Box(lo:center-size,hi:center+size)
        }
        var invariantPairs = Set<Int>()
        var symmetric = [Int:Bool]()
        func symmetricAboutOwnAxis(_ index: Int) async throws -> Bool {
            if let hit = symmetric[index] { return hit }
            let body = stock[index]
            let axis = body.group == 3 ? AssemblyAxis(origin:A,direction:[1,0,0]) : AssemblyAxis(origin:C,direction:[0,0,1])
            let result = try await geometry.isRotationInvariant(body.body.scene.solid,about:axis)
            symmetric[index] = result
            return result
        }
        let path = positions.count == 1 ? positions + positions : positions
        for (p,q) in zip(path,path.dropFirst()) {
            try Task.checkCancellation()
            report.segments += 1
            let mid = p.mix(q,0.5), delta = radius(p,mid)
            let boxes = stock.map { box($0,at:mid,delta:delta) }
            for i in selected {
                report.sweptMinimum = simd_min(report.sweptMinimum,boxes[i].lo)
                report.sweptMaximum = simd_max(report.sweptMaximum,boxes[i].hi)
            }
            for i in selected {
                try Task.checkCancellation()
                for j in obstacles where i != j && stock[i].group != stock[j].group {
                    if moving == nil && against == nil && stock[j].group >= 0 && i > j { continue }
                    guard boxes[i].near(boxes[j],gap) else { continue }
                    let s = stock[i], t = stock[j]
                    // Cancel the shared tilt. Relative C rotation cannot
                    // change either part's Z interval in the tilted frame.
                    if min(s.group,t.group) == 3 && max(s.group,t.group) == 4 &&
                        abs(s.center.z-t.center.z) > s.extent.z+t.extent.z+gap+1e-7 { continue }
                    let key = i * stock.count + j
                    if invariantPairs.contains(key) { continue }
                    let low = min(s.group,t.group), high = max(s.group,t.group)
                    // Strip common slide travel, or cancel A for the relative table spin.
                    let slides = low >= 0 && high < 3
                    let table = low == 3 && high == 4
                    var fixedGap = false
                    if (low == -1 && high == 3) || table {
                        fixedGap = try await symmetricAboutOwnAxis(s.group == high ? i : j)
                    }
                    report.candidatePairs += 1
                    var intervals = [(p,q,0)]
                    while let (l,h,depth) = intervals.popLast() {
                        try Task.checkCancellation()
                        let point = l.mix(h,0.5), d = radius(l,point)
                        var travel = bound(s,d) + bound(t,d)
                        var relative = point, variation = d
                        if slides {
                            relative.x = 0; variation.x = 0
                            if low == 1 { relative.y = 0; variation.y = 0 }
                            travel = bound(s,variation) + bound(t,variation)
                        } else if table {
                            relative.a = 0; variation.a = 0
                            travel = bound(s,variation) + bound(t,variation)
                        }
                        if fixedGap { travel = 0 }
                        if (depth > 0 || table || slides) &&
                            !box(s,at:relative,delta:variation).near(box(t,at:relative,delta:variation),gap) { continue }
                        if travel > 5 && depth < 7 {
                            intervals.append((point,h,depth+1))
                            intervals.append((l,point,depth+1))
                            continue
                        }
                        if report.exactChecks >= budget {
                            report.status = "inconclusive"; report.position = point
                            report.pair = [s.body.id,t.body.id]
                            return report
                        }
                        let pose = rig.pose(.zero,axes:point)
                        let sample = try await geometry.clearance(between:s.body,and:t.body,in:pose)
                        report.exactChecks += 1
                        let hit = sample.distance <= 1e-7 || sample.fallsBelow(gap)
                        if fixedGap && !hit { invariantPairs.insert(key) }
                        if !hit && (travel == 0 || sample.distance > gap + travel + 1e-7) { continue }
                        if hit || depth >= 20 || report.exactChecks >= budget {
                            report.status = hit ? "blocked" : "inconclusive"
                            report.position = point
                            report.distanceMM = sample.distance
                            report.pair = [s.body.id,t.body.id]
                            return report
                        }
                        intervals.append((point,h,depth+1))
                        intervals.append((l,point,depth+1))
                    }
                }
            }
        }
        return report
    }
}
