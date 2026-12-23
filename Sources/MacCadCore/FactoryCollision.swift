import Foundation
import MacCadSketch
import simd

/// MOD-104. Check authored solids through a Robot Cell program, including hidden
/// bodies. Cable paths and material changes to the original stock are excluded.
public enum FactoryCollision {
    public struct Pair: Codable, Hashable, Sendable {
        public var first, second: CADID
        public init(first: CADID, second: CADID) { self.first = first; self.second = second }
        fileprivate var key: Pair { first < second ? self : Pair(first: second, second: first) }
    }
    public struct Hit: Encodable, Sendable {
        public let first, second: CADID
        public let seconds, gapMM, overlapMM3: Double
        /// On overlap, a vertex of the shared volume replaces distance witnesses.
        public let firstPoint, secondPoint: SIMD3<Double>
        public let hasWitness: Bool
    }
    public enum Status: String, Encodable, Sendable { case clear, contact, unresolved }
    public struct Contacts: Encodable, Sendable {
        public let hits: [Hit]
        public let probes: Int
        public let seconds: Double
        /// Non-nil for an incomplete search, including a blocked input signal.
        public let reason: String?
    }
    public struct Report: Encodable, Sendable {
        public let status: Status
        /// A confirmed violation, if found. On unresolved runs there may be an earlier one.
        public let hit: Hit?
        /// Closest exact probe only. The broad phase can certify an interval with no probes.
        public let closest: Hit?
        public let clearThroughSeconds: Double
        /// Maximum bracket width for the first confirmed contact. Short
        /// windows refine to 0.1 ms, long machine cycles to 1 ms.
        public let timeToleranceSeconds: Double
        public let reason: String?
        public let pair: Pair?
        public let probes: Int
        public let from, to, clearanceMM: Double
    }

    /// Empty filters check every cross-group pair involving at least one cell body.
    /// Nonempty pairs include only those pairs, even within a rigid group. A selection
    /// requires at least one endpoint in the set. Allowed pairs are unordered.
    public static func check(in part: PartEvaluation, cell: RobotCell, signals: Set<String> = [],
                             clearanceMM: Double = 0, selected: Set<CADID> = [], pairs: [Pair] = [],
                             allowed: [Pair] = [], from: Double = 0, to: Double? = nil, budget: Int = 4096,
                             using geometry: GeometryService) async throws -> Report {
        try await check(bodies: machine(part), cell: cell, signals: signals, clearanceMM: clearanceMM,
                               selected: selected, pairs: pairs, allowed: allowed, from: from,
                               to: to, budget: budget, using: geometry)
    }

    /// List contacts at one instant for explicit review. Never infer an exception
    /// from an overlap: a bad initial setup can be the collision itself.
    public static func contacts(in part: PartEvaluation, cell: RobotCell, signals: Set<String> = [],
                                seconds: Double = 0, clearanceMM: Double = 0, selected: Set<CADID> = [],
                                allowed: [Pair] = [], budget: Int = 4096, using geometry: GeometryService) async throws -> Contacts {
        try await contacts(bodies: machine(part), cell: cell, signals: signals, seconds: seconds,
                           clearanceMM: clearanceMM, selected: selected, allowed: allowed, budget: budget, using: geometry)
    }

    public static func contacts(bodies: [EvaluatedBody], cell: RobotCell, signals: Set<String> = [],
                                seconds: Double = 0, clearanceMM: Double = 0, selected: Set<CADID> = [],
                                allowed: [Pair] = [], budget: Int = 4096, using geometry: GeometryService) async throws -> Contacts {
        let (report, hits) = try await run(bodies: bodies, cell: cell, signals: signals, clearanceMM: clearanceMM,
                                           selected: selected, pairs: [], allowed: allowed, from: seconds,
                                           to: seconds, budget: budget, collect: true, using: geometry)
        return Contacts(hits: hits, probes: report.probes, seconds: seconds, reason: report.reason)
    }

    private static func machine(_ part: PartEvaluation) throws -> [EvaluatedBody] {
        let bodies = part.assembledBodies
        guard part.rebuildIssues.isEmpty, Set(bodies.map(\.id)) == Set(part.active.keys) else {
            throw SketchError.invalid("Resolve rebuild issues before checking machine motion.")
        }
        return bodies
    }

    private typealias P = SIMD3<Double>
    private typealias Frame = RobotCell.Frame
    private static let distanceTolerance = 1e-6

    private struct Body {
        let source: EvaluatedBody
        let group: Int
        let center, half: P
        var id: CADID { source.id }
    }

    private struct Envelope {
        let body: Body
        let pose: AssemblyRigidPose
        let center, half: P
        let link, slide: Int
        let shift: P
        let radius: Double
        var low: P { center - half - shift - radius }
        var high: P { center + half + shift + radius }
    }

    /// On a single step every joint and slide is monotone. Bound travel to
    /// either end by changing joints one at a time, base first. Each change
    /// is an isometry of the remaining chain. Its lever arm is therefore
    /// measured in the middle frame, even if several upstream axes turn.
    private struct Span {
        let frame: Frame
        let pivots, axes: [P]
        let angles: [Double]
        let shifts: [P]
        let links: Int
        let inverseTurn: [Int]

        init(cell: RobotCell, start: Frame, middle: Frame, end: Frame) {
            frame = middle
            links = cell.links.count
            pivots = middle.pose.pivots
            var directions = [P](), turns = [Double](), displacements = [P]()
            // Upstream turns can point a downstream slide away from its
            // middle-frame direction. Then expand all three coordinates.
            func translation(_ direction: P, _ travel: Double, _ count: Int) -> P {
                turns.prefix(count).contains { $0 > 0 } ? P(repeating: travel) : simd_abs(direction) * travel
            }
            for (i, joint) in cell.arm.joints.enumerated() {
                let direction = middle.carrier(i-1).rotation.act(simd_normalize(joint.axis))
                let value = middle.pose.values[i]
                let delta = max(abs(start.pose.values[i]-value), abs(end.pose.values[i]-value))
                directions.append(direction)
                turns.append(joint.kind == .revolute ? min(2, delta * .pi / 180) : 0)
                displacements.append(joint.kind == .prismatic ? translation(direction, delta, i) : .zero)
            }
            for (i, slide) in cell.slides.enumerated() {
                let direction = middle.carrier(slide.parent ?? -1).rotation.act(simd_normalize(slide.axis))
                let value = middle.slides[i]
                let delta = max(abs(start.slides[i]-value), abs(end.slides[i]-value))
                displacements.append(translation(direction, delta, (slide.parent ?? -1) + 1))
            }
            // A spindle followed by its inverse datum is a stationary branch.
            // Only cancel exact counter-turns about one line. An intervening axial
            // slide commutes with both. Never use matching end poses as proof.
            var mates = Array(repeating:-1,count:links)
            let joints = cell.arm.joints
            for i in joints.indices where turns[i] > 0 && mates[i] < 0 {
                let a = joints[i]
                // Restrict the exact test to coordinate axes. A near-parallel
                // pair still gets the full rotational travel bound.
                guard simd_abs(a.axis).sum() == 1, simd_length_squared(a.axis) == 1 else { continue }
                for j in (i+1)..<links {
                    let b = joints[j]
                    guard b.axis == a.axis || b.axis == -a.axis else { break }
                    if b.kind == .prismatic { continue }
                    let sign: Double = b.axis == a.axis ? -1 : 1
                    if simd_cross(b.pivot-a.pivot,a.axis) == .zero,
                       start.pose.values[i] == sign * start.pose.values[j],
                       end.pose.values[i] == sign * end.pose.values[j],
                       middle.pose.values[i] == sign * middle.pose.values[j] {
                        mates[i] = j
                        mates[j] = i
                    }
                    break
                }
            }
            inverseTurn = mates
            axes = directions
            angles = turns
            shifts = displacements
        }

        func turnRadius(_ center: P, _ half: P, _ i: Int, from first: Int, through last: Int) -> Double {
            guard angles[i] > 0 else { return 0 }
            let mate = inverseTurn[i]
            if mate >= first && mate <= last { return 0 }
            return angles[i] * (simd_length(simd_cross(center - pivots[i], axes[i])) + simd_length(half))
        }

        func bounds(_ body: Body, cell: RobotCell) -> Envelope {
            let carrier: Int, pose: AssemblyRigidPose
            if body.group >= frame.transforms.count {
                let index = body.group - frame.transforms.count
                carrier = frame.carriers[index]
                pose = frame.workpieces[index]
            } else {
                carrier = body.group
                pose = frame.carrier(carrier)
            }
            let slide = carrier >= links ? carrier : -1
            let link = slide < 0 ? carrier : (cell.slides[slide-links].parent ?? -1)
            let center = pose.point(body.center)
            let basis = simd_double3x3(pose.rotation)
            let half = simd_abs(basis.columns.0) * body.half.x + simd_abs(basis.columns.1) * body.half.y
                + simd_abs(basis.columns.2) * body.half.z
            var radius = 0.0
            var shift = slide < 0 ? P.zero : shifts[slide]
            for i in 0..<(link+1) {
                radius += turnRadius(center, half, i, from:0, through:link)
                shift += shifts[i]
            }
            return Envelope(body: body, pose: pose, center: center, half: half, link: link,
                            slide: slide, shift: shift, radius: radius)
        }

        /// A common moving base cannot change a pair's gap. Factor it out
        /// before subdividing, especially for bearings and fingers on the wrist.
        func relativeTravel(_ a: Envelope, _ b: Envelope) -> (shift: P, radius: Double) {
            if a.link == b.link && a.slide == b.slide { return (.zero, 0) }
            let first = min(a.link, b.link) + 1
            if first == 0 { return (a.shift + b.shift, a.radius + b.radius) }
            var shift = P.zero, radius = 0.0
            for box in [a, b] {
                if box.slide >= 0 { shift += shifts[box.slide] }
                for i in first..<(box.link+1) {
                    radius += turnRadius(box.center, box.half, i, from:first, through:box.link)
                    shift += shifts[i]
                }
            }
            return (shift, radius)
        }
    }

    /// Repeated strokes revisit the same relative poses. At unchanged relative
    /// orientation, the gap cannot decrease by more than the translation.
    private struct Certificate {
        let pose: AssemblyRigidPose
        let gap: Double
        func covers(_ other: AssemblyRigidPose, margin: Double) -> Bool {
            gap > margin && pose.rotation.vector == other.rotation.vector &&
                simd_distance_squared(pose.translation, other.translation) < (gap-margin)*(gap-margin)
        }
    }

    public static func check(bodies: [EvaluatedBody], cell: RobotCell, signals: Set<String> = [],
                             clearanceMM: Double = 0, selected: Set<CADID> = [], pairs: [Pair] = [],
                             allowed: [Pair] = [], from: Double = 0, to: Double? = nil, budget: Int = 4096,
                             using geometry: GeometryService) async throws -> Report {
        try await run(bodies: bodies, cell: cell, signals: signals, clearanceMM: clearanceMM,
                      selected: selected, pairs: pairs, allowed: allowed, from: from,
                      to: to, budget: budget, collect: false, using: geometry).0
    }

    private static func run(bodies: [EvaluatedBody], cell: RobotCell, signals: Set<String>,
                            clearanceMM: Double, selected: Set<CADID>, pairs: [Pair],
                            allowed: [Pair], from: Double, to: Double?, budget: Int,
                            collect: Bool, using geometry: GeometryService) async throws -> (Report, [Hit]) {
        try Task.checkCancellation()
        let members = Set(bodies.map(\.id))
        try cell.validate(members: members)
        let end = to ?? cell.duration
        let include = Set(pairs.map(\.key)), exclude = Set(allowed.map(\.key))
        guard members.count >= 2, members.count == bodies.count, selected.isSubset(of: members),
              (0...cell.duration).contains(from), (from...cell.duration).contains(end),
              (0...100_000).contains(clearanceMM), (1...65_536).contains(budget) else {
            throw SketchError.invalid("Check the active bodies, cycle range, 0–100000 mm gap and 1–65536 solid probes.")
        }
        guard include.isDisjoint(with: exclude),
              include.union(exclude).allSatisfy({ $0.first != $0.second && members.contains($0.first) && members.contains($0.second) }),
              include.allSatisfy({ selected.isEmpty || selected.contains($0.first) || selected.contains($0.second) }) else {
            throw SketchError.invalid("Choose distinct active bodies in each pair. Check for conflicting pair filters.")
        }
        let groups = cell.links + cell.slides.map(\.bodies) + cell.loads.map(\.bodies)
        var owners = [CADID: Int]()
        for (i, ids) in groups.enumerated() { for id in ids { owners[id] = i } }
        let focus = Set(include.flatMap { [$0.first, $0.second] })
        var objects = [Body]()
        for b in bodies where focus.isEmpty || focus.contains(b.id) {
            let p = b.scene.properties
            guard p.solidCount == 1 else { throw SketchError.invalid("Each checked body must be one solid.") }
            objects.append(Body(source: b, group: owners[b.id] ?? -1,
                                center: (p.minimum+p.maximum)/2, half: (p.maximum-p.minimum)/2))
        }
        guard !owners.isEmpty || !include.isEmpty else {
            throw SketchError.invalid("Assign bodies to the machine or select specific body pairs.")
        }
        let byID = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, $0) })
        let timeTolerance = min(0.001, max(0.0001, (end - from) / 20_000))
        var probes = 0, intervals = 0, clearThrough = from
        var hit: Hit?, closest: Hit?, pendingPair: Pair?
        var hits = [Hit]()
        var clearances = [Pair: [Certificate]]()
        func report(_ reason: String? = nil) -> (Report, [Hit]) {
            let status: Status = reason != nil ? .unresolved : hit == nil ? .clear : .contact
            let pair = hit.map { Pair(first: $0.first, second: $0.second) }
            return (Report(status: status, hit: hit, closest: closest, clearThroughSeconds: clearThrough,
                          timeToleranceSeconds: timeTolerance, reason: reason,
                          pair: reason == nil ? pair : pendingPair, probes: probes,
                          from: from, to: end, clearanceMM: clearanceMM), hits)
        }
        let last = try cell.frame(at: end, signals: signals)
        if last.seconds < from { return report("Waiting for \(last.waiting ?? "a signal") before the requested range.") }
        var times = [from], elapsed = 0.0
        for step in cell.steps {
            elapsed += step.seconds
            if elapsed > from && elapsed < last.seconds { times.append(elapsed) }
        }
        if last.seconds > from { times.append(last.seconds) }
        var initial = try cell.frame(at: from, signals: signals)
        let pad = clearanceMM + distanceTolerance
        for (index, t) in times.enumerated() {
            let final = try cell.frame(at: t, signals: signals)
            // Test each key explicitly, so grazing exactly at a limit is detected.
            var stack = [(initial, final, include)]
            if index > 0 { stack.append((final, final, include)) }
            while let (left, right, candidates) = stack.popLast() {
                try Task.checkCancellation()
                if let hit, hit.seconds - left.seconds <= timeTolerance { return report() }
                intervals += 1
                if intervals > 32_768 { return report("Interval limit reached. Check a shorter time range.") }
                let instant = left.seconds == right.seconds
                let mid = instant ? left : try cell.frame(at: (left.seconds+right.seconds)/2, signals: signals)
                let span = Span(cell: cell, start: left, middle: mid, end: right)
                // A pair certified for the parent interval is also clear on
                // both halves. Rebuild only the remaining swept bounds.
                let active = candidates.isEmpty ? objects :
                    Set(candidates.flatMap { [$0.first, $0.second] }).compactMap { byID[$0] }
                let boxes = active.map { span.bounds($0, cell: cell) }.sorted {
                    let x = $0.low.x, y = $1.low.x
                    return x == y ? $0.body.id < $1.body.id : x < y
                }
                var split = Set<Pair>()
                // A long rotary stroke can briefly bring hundreds of
                // thousands of swept boxes together. Bound the worklist,
                // falling back to the parent scan if it fills up.
                let limitPairs = 2048
                var solids = [CADID: Solid]()
                func positioned(_ box: Envelope) async throws -> Solid {
                    if let cached = solids[box.body.id] { return cached }
                    let source = box.body.source.scene.solid
                    let result = box.pose.isIdentity ? source : try await geometry.transform(source, by: box.pose.editableTransform)
                    solids[box.body.id] = result
                    return result
                }
                scan: for i in boxes.indices {
                    if i % 32 == 0 { try Task.checkCancellation() }
                    let a = boxes[i], limit = a.high.x + pad
                    for j in (i+1)..<boxes.count {
                        let b = boxes[j]
                        if b.low.x > limit { break }
                        if include.isEmpty && a.body.group == b.body.group { continue }
                        if !selected.isEmpty && !selected.contains(a.body.id) && !selected.contains(b.body.id) { continue }
                        let delta = simd_abs(a.center - b.center) - a.half - b.half
                        let residual = simd_max(.zero, delta - a.shift - b.shift)
                        if simd_length(residual) > pad + a.radius + b.radius { continue }
                        let travel = span.relativeTravel(a,b)
                        if simd_length(simd_max(.zero, delta - travel.shift)) > pad + travel.radius { continue }
                        let drift = simd_length(travel.shift) + travel.radius
                        let distance = simd_length(simd_max(.zero, delta))
                        if distance > pad + drift { continue }
                        let pair = Pair(first: a.body.id, second: b.body.id).key
                        if !candidates.isEmpty && !candidates.contains(pair) || exclude.contains(pair) { continue }
                        pendingPair = pair
                        // Large remote pairs need local bounds first, not an expensive common solid.
                        if !instant && distance > pad && drift > 2 {
                            if split.count < limitPairs { split.insert(pair) }
                            continue
                        }
                        let relative = pair.first == a.body.id ? a.pose.inverse.composed(with: b.pose)
                                                               : b.pose.inverse.composed(with: a.pose)
                        if clearances[pair]?.contains(where: { $0.covers(relative, margin: pad + drift + 1e-8) }) == true { continue }
                        guard probes < budget else { return report("Solid probe limit reached. Narrow the range or increase the budget.") }
                        probes += 1
                        let gap: BodyClearance
                        do {
                            let first = try await positioned(a), second = try await positioned(b)
                            gap = try await geometry.clearance(between: first, and: second)
                        } catch {
                            try Task.checkCancellation()
                            return report("Could not measure this solid pair. \(error.localizedDescription)")
                        }
                        let shared = gap.overlapMesh.flatMap { mesh in mesh.vertices.first.map { $0.position + mesh.origin } }
                        let probe = Hit(first: a.body.id, second: b.body.id, seconds: mid.seconds,
                                        gapMM: gap.distance, overlapMM3: gap.overlapVolume,
                                        firstPoint: shared ?? gap.firstPoint, secondPoint: shared ?? gap.secondPoint,
                                        hasWitness: gap.overlapVolume == 0 || shared != nil)
                        if probe.gapMM < (closest?.gapMM ?? .infinity) { closest = probe }
                        if probe.gapMM <= pad || probe.overlapMM3 > 0 {
                            if mid.seconds < (hit?.seconds ?? .infinity) { hit = probe }
                            if collect { hits.append(probe); continue }
                            // The scan stopped early. Include all unvisited
                            // pairs in the search for an earlier collision.
                            split.insert(pair)
                            break scan
                        }
                        if !collect, (clearances[pair]?.count ?? 0) < 512 {
                            clearances[pair, default: []].append(Certificate(pose: relative, gap: probe.gapMM))
                        }
                        if probe.gapMM <= pad + drift && split.count < limitPairs { split.insert(pair) }
                    }
                }
                if instant { continue }
                if split.isEmpty {
                    clearThrough = right.seconds
                } else if let hit, hit.seconds - left.seconds <= timeTolerance {
                    return report()
                } else if right.seconds - left.seconds < 1e-7 {
                    pendingPair = split.first
                    return report("Possible grazing contact below time resolution.")
                } else {
                    if mid.seconds < (hit?.seconds ?? .infinity) {
                        let remaining = split.count < limitPairs ? split : candidates
                        stack.append((mid, right, remaining))
                        stack.append((left, mid, remaining))
                    } else {
                        stack.append((left, mid, candidates))
                    }
                }
            }
            if hit != nil { return report() }
            initial = final
        }
        if let waiting = last.waiting, end > last.seconds {
            pendingPair = nil
            return report("Waiting for \(waiting). Supply the signal to check the remaining travel.")
        }
        return report()
    }
}
