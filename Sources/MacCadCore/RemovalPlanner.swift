import Foundation
import MacCadSketch
import simd

/// Straight pulls in assembled world coordinates. A removed part is set
/// aside, so subsequent steps depend only on the set of remaining bodies.
public enum RemovalPlanner {
    public enum Direction: String, CaseIterable, Codable, Sendable {
        case right = "+x", left = "-x", back = "+y", front = "-y", up = "+z", down = "-z"
        var axis: Int { switch self { case .left, .right: 0; case .front, .back: 1; case .up, .down: 2 } }
        var sign: Double { switch self { case .right, .back, .up: 1; default: -1 } }
    }

    public struct Pull: Sendable {
        public let bodies: [CADID], direction: Direction, translation: SIMD3<Double>
        /// Relative to the mounted position. A partial pull leaves the group here for its next leg.
        public fileprivate(set) var startOffset = SIMD3<Double>.zero, exits = true
        public var endOffset: SIMD3<Double> { startOffset + translation }
        public var distance: Double { abs(translation[direction.axis]) }
        public fileprivate(set) var blocked = Set<CADID>(), unknown = Set<CADID>()
    }

    public struct Plan: Sendable {
        public enum Status: String, Sendable { case clear, blocked, unresolved }
        public let status: Status, steps: [Pull]
        /// All paths before removing anything. Obstacles are relative to the starting assembly.
        public let paths: [[Pull]]
        public let probes: Int, exhausted, searchLimited: Bool, candidatesTested: Int
        /// Authored route through the first obstruction. Only a completely verified route populates steps.
        public fileprivate(set) var serviceSteps: [Pull]?
        /// Distances are relative to the start of the failed leg, never to the mounted position.
        public fileprivate(set) var serviceStop: Trace?
    }

    public static let probeLimit = 1024
    public static let serviceResolutionMM = 0.01

    public struct ServiceStep: Sendable, Hashable, Codable {
        public let bodyIDs: [CADID]?
        public let direction: Direction
        public let distanceMM: Double?

        public init(bodyIDs: [CADID]? = nil, direction: Direction, distanceMM: Double? = nil) {
            self.bodyIDs = bodyIDs
            self.direction = direction
            self.distanceMM = distanceMM
        }
    }

    /// Each rigid group may move along several axes before its final exit.
    /// Earlier groups are set aside only once completely beyond the assembled bounds.
    public static func service(in part: PartEvaluation, target: [CADID], steps: [ServiceStep], offset: Double = 2,
                               using geometry: GeometryService) async throws -> Plan {
        let bodies = part.assembledBodies
        guard part.rebuildIssues.isEmpty, Set(bodies.map(\.id)) == Set(part.active.keys) else {
            throw GeometryFailure(.invalidInput, "Finish rebuilding the assembly before checking service access.")
        }
        return try await service(bodies: bodies, target: target, steps: steps, offset: offset, using: geometry)
    }

    static func service(bodies: [EvaluatedBody], target: [CADID], steps: [ServiceStep], offset: Double = 2,
                        using geometry: GeometryService) async throws -> Plan {
        let active = Set(bodies.map(\.id)), targetIDs = Set(target)
        guard (1...9).contains(steps.count), (0.001...1000).contains(offset),
              !target.isEmpty, targetIDs.count == target.count, targetIDs.isSubset(of: active),
              let final = steps.last, final.distanceMM == nil, Set(final.bodyIDs ?? target) == targetIDs else {
            throw GeometryFailure(.invalidInput, "Use 1–9 moves and finish with a full exit for the active target group.")
        }
        // Validate the entire request before spending any of the probe budget.
        var aside = Set<CADID>(), continuing: Set<CADID>?
        for (index, step) in steps.enumerated() {
            let group = step.bodyIDs ?? target, ids = Set(group)
            guard (1...GeometryService.maximumAssemblyBodyCount).contains(group.count), ids.count == group.count,
                  ids.isSubset(of: active), ids.isDisjoint(with: aside), continuing == nil || continuing == ids,
                  step.distanceMM.map({ (0.001...10_000).contains($0) }) ?? true else {
                throw GeometryFailure(.invalidInput, "Check move \(index + 1). Keep the same active group until exit, use 0.001–10000 mm per move and never reuse a removed body.")
            }
            if step.distanceMM == nil { aside.formUnion(ids); continuing = nil } else { continuing = ids }
        }
        let sorted = bodies.sorted { $0.id < $1.id }, bounds = try Bounds(sorted)
        var budget = Budget(), route = [Pull](), start = SIMD3<Double>.zero
        aside.removeAll()
        func result(_ status: Plan.Status) -> Plan {
            Plan(status: status, steps: status == .clear ? route : [], paths: [], probes: budget.probes,
                 exhausted: budget.exhausted, searchLimited: false, candidatesTested: 0, serviceSteps: route)
        }
        for step in steps {
            try Task.checkCancellation()
            let group = step.bodyIDs ?? target, ids = Set(group), axis = step.direction.axis
            var moving = [EvaluatedBody]()
            for body in sorted where ids.contains(body.id) {
                if start == .zero { moving.append(body); continue }
                try Task.checkCancellation()
                let scene = try await geometry.translatedScene(of: body.scene, by: start)
                moving.append(EvaluatedBody(version: body.version, scene: scene, rgba: body.rgba))
            }
            let span = try Bounds(moving)
            let exit = step.direction.sign > 0 ? bounds.upper[axis] - span.lower[axis] + offset
                                                : span.upper[axis] - bounds.lower[axis] + offset
            let distance = step.distanceMM ?? exit
            guard distance > 0 else {
                throw GeometryFailure(.invalidInput, "This group has already cleared the exit. Shorten the preceding move.")
            }
            var delta = SIMD3<Double>.zero
            delta[axis] = distance * step.direction.sign
            let obstacles = sorted.filter { !ids.contains($0.id) && !aside.contains($0.id) }
            var path = try await probe(moving, against: obstacles, group: group, direction: step.direction,
                                       delta: delta, budget: &budget, using: geometry)
            path.startOffset = start
            path.exits = step.distanceMM == nil
            route.append(path)
            if !path.blocked.isEmpty {
                let stop = try await refine(moving, against: obstacles, full: path, resolution: serviceResolutionMM,
                                            budget: &budget, using: geometry)
                var plan = result(.blocked)
                plan.serviceStop = stop
                return plan
            }
            if !path.unknown.isEmpty { return result(.unresolved) }
            if path.exits { aside.formUnion(ids) }
            start = path.exits ? .zero : path.endOffset
        }
        return result(.clear)
    }

    public static func plan(in part: PartEvaluation, target: [CADID], removable: [CADID] = [],
                            discoverUpTo: Int? = nil, fixed: [CADID] = [],
                            directions: [Direction] = Direction.allCases, offset: Double = 2,
                            using geometry: GeometryService) async throws -> Plan {
        let bodies = part.assembledBodies
        guard part.rebuildIssues.isEmpty, Set(bodies.map(\.id)) == Set(part.active.keys) else {
            throw GeometryFailure(.invalidInput, "Finish rebuilding the assembly before checking removal.")
        }
        return try await plan(bodies: bodies, target: target, removable: removable,
                              discoverUpTo: discoverUpTo, fixed: fixed,
                              directions: directions, offset: offset, using: geometry)
    }

    static func plan(bodies: [EvaluatedBody], target: [CADID], removable: [CADID],
                     discoverUpTo: Int? = nil, fixed: [CADID] = [],
                     directions: [Direction], offset: Double, using geometry: GeometryService) async throws -> Plan {
        let ids = Set(target + removable)
        guard (1...GeometryService.maximumAssemblyBodyCount).contains(target.count), removable.count <= 8, ids.count == target.count + removable.count,
              ids.isSubset(of: Set(bodies.map(\.id))), !directions.isEmpty, Set(directions).count == directions.count,
              (0.001...1_000).contains(offset) else {
            throw GeometryFailure(.invalidInput, "Choose 1–\(GeometryService.maximumAssemblyBodyCount) active target bodies, up to 8 other removable parts, distinct pull directions and an exit offset of 0.001–1000 mm.")
        }
        guard discoverUpTo.map({ (1...8).contains($0) && removable.isEmpty }) ?? fixed.isEmpty,
              Set(fixed).count == fixed.count, ids.isDisjoint(with: fixed), Set(fixed).isSubset(of: Set(bodies.map(\.id))) else {
            throw GeometryFailure(.invalidInput, "Use discoverUpTo from 1 to 8 instead of a removable list. Reserve distinct, active non-target bodies with fixedBodyIDs only during discovery.")
        }
        let sorted = bodies.sorted { $0.id < $1.id }
        let bounds = try Bounds(sorted)
        var budget = Budget()
        func evaluate(_ group: [CADID]) async throws -> [Pull] {
            let moving = sorted.filter { group.contains($0.id) }
            let fixed = sorted.filter { !group.contains($0.id) }
            let span = try Bounds(moving)
            var options = [Pull]()
            for direction in group == target ? directions : Direction.allCases {
                try Task.checkCancellation()
                let axis = direction.axis
                var delta = SIMD3<Double>.zero
                delta[axis] = direction.sign > 0 ? bounds.upper[axis] - span.lower[axis] + offset
                                                : bounds.lower[axis] - span.upper[axis] - offset
                let path = try await probe(moving, against: fixed, group: group, direction: direction,
                                           delta: delta, budget: &budget, using: geometry)
                options.append(path)
            }
            return options
        }

        let direct = try await evaluate(target)
        if let limit = discoverUpTo {
            var cache = [CADID: [Pull]]()
            let reserved = Set(fixed + target)
            var limited = false
            func discover(optimistic: Bool) async throws -> [Pull]? {
                var queue = [[CADID]()] // Each entry is a sorted set of possible prerequisites.
                var seen = Set(queue)
                var best: [Pull]?
                while !queue.isEmpty {
                    try Task.checkCancellation()
                    let candidates = queue.removeFirst()
                    if let best, candidates.count >= best.count { break }
                    var paths = [direct]
                    for id in candidates {
                        if let known = cache[id] {
                            paths.append(known)
                        } else {
                            guard cache.count < 32, !budget.exhausted else { limited = true; return best }
                            let options = try await evaluate([id])
                            cache[id] = options
                            paths.append(options)
                        }
                    }
                    if let route = search(paths, candidates, allowUnknown: optimistic) {
                        if optimistic { return route }
                        if best.map({ shorter(route, than: $0) }) ?? true { best = route }
                        continue
                    }
                    guard candidates.count < limit, candidates.count + 2 <= (best?.count ?? Int.max) else { continue }
                    // Grow only along an actual obstruction. Every minimal
                    // solution is reachable this way. An independent part
                    // that no pull encounters never needs to be removed.
                    for path in paths.joined() {
                        let blockers = optimistic ? path.blocked : path.blocked.union(path.unknown)
                        guard blockers.count <= limit, reserved.isDisjoint(with: blockers) else { continue }
                        let next = blockers.union(candidates).sorted()
                        guard next.count <= limit, next.count > candidates.count, !seen.contains(next) else { continue }
                        guard seen.count < 256 else { limited = true; continue }
                        seen.insert(next)
                        queue.append(next)
                    }
                    queue.sort { $0.count == $1.count ? $0.lexicographicallyPrecedes($1) : $0.count < $1.count }
                }
                return best
            }
            let route = try await discover(optimistic: false)
            var status = Plan.Status.clear
            if route == nil {
                let possible = try await discover(optimistic: true)
                status = possible != nil || limited ? .unresolved : .blocked
            }
            let chosen = route?.dropLast().flatMap(\.bodies) ?? Array(cache.keys.sorted().prefix(8))
            return Plan(status: status, steps: route ?? [], paths: [direct] + chosen.compactMap { cache[$0] },
                        probes: budget.probes, exhausted: budget.exhausted, searchLimited: limited, candidatesTested: cache.count)
        }

        var paths = [direct]
        for id in removable { paths.append(try await evaluate([id])) }

        let verified = search(paths, removable, allowUnknown: false)
        var status = Plan.Status.clear
        if verified == nil {
            status = search(paths, removable, allowUnknown: true) == nil ? .blocked : .unresolved
        }
        return Plan(status: status, steps: verified ?? [], paths: paths, probes: budget.probes, exhausted: budget.exhausted,
                    searchLimited: false, candidatesTested: removable.count)
    }

    private static func probe(_ moving: [EvaluatedBody], against fixed: [EvaluatedBody], group: [CADID],
                              direction: Direction, delta: SIMD3<Double>, budget: inout Budget,
                              using geometry: GeometryService) async throws -> Pull {
        var path = Pull(bodies: group, direction: direction, translation: delta)
        for body in moving {
            let box = body.scene.properties
            let lower = box.minimum + simd_min(.zero, delta)
            let upper = box.maximum + simd_max(.zero, delta)
            var envelope: Solid?
            var attempted = false
            for obstacle in fixed where !path.blocked.contains(obstacle.id) {
                let other = obstacle.scene.properties
                guard (0..<3).allSatisfy({ lower[$0] < other.maximum[$0] && upper[$0] > other.minimum[$0] }) else { continue }
                guard budget.take() else { path.unknown.insert(obstacle.id); continue }
                try Task.checkCancellation()
                if !attempted, delta != .zero {
                    attempted = true
                    envelope = try? await geometry.sliderEnvelope(of: body.scene.solid, travel: delta)
                }
                let result = try await overlap(body, envelope, obstacle, delta, using: geometry)
                switch result {
                case .some(true):
                    path.blocked.insert(obstacle.id)
                    path.unknown.remove(obstacle.id)
                case nil: path.unknown.insert(obstacle.id)
                case .some(false): break
                }
            }
        }
        try Task.checkCancellation()
        return path
    }

    public struct Trace: Sendable {
        public let status: Plan.Status, exitDistance: Double
        /// Nil means that even the start has no clearance proof; `hitBy` is a hit along this prefix.
        public let clearThrough, hitBy: Double?
        public let lastProbe: Pull, probes: Int, exhausted: Bool

        public func localized(within resolution: Double) -> Bool {
            guard let hitBy else { return false }
            return hitBy == 0 || clearThrough.map { hitBy - $0 <= resolution } == true
        }
    }

    public static func trace(in part: PartEvaluation, bodyID: CADID, direction: Direction,
                             setAside: [CADID], resolution: Double, using geometry: GeometryService) async throws -> Trace {
        let bodies = part.assembledBodies
        guard part.rebuildIssues.isEmpty, Set(bodies.map(\.id)) == Set(part.active.keys) else {
            throw GeometryFailure(.invalidInput, "Finish rebuilding the assembly before tracing a pull.")
        }
        return try await trace(bodies: bodies, bodyID: bodyID, direction: direction, setAside: setAside,
                               resolution: resolution, using: geometry)
    }

    static func trace(bodies: [EvaluatedBody], bodyID: CADID, direction: Direction, setAside: [CADID],
                      resolution: Double, using geometry: GeometryService) async throws -> Trace {
        guard let body = bodies.first(where: { $0.id == bodyID }), setAside.count <= 8,
              !setAside.contains(bodyID), Set(setAside).count == setAside.count,
              Set(setAside).isSubset(of: Set(bodies.map(\.id))), (0.0001...1).contains(resolution) else {
            throw GeometryFailure(.invalidInput, "Choose an active part, up to eight distinct parts to set aside and a resolution of 0.0001–1 mm.")
        }
        let bounds = try Bounds(bodies), axis = direction.axis, box = body.scene.properties
        let exit = direction.sign > 0 ? bounds.upper[axis] - box.minimum[axis] + 2
                                      : box.maximum[axis] - bounds.lower[axis] + 2
        var budget = Budget()
        let obstacles = bodies.filter { $0.id != bodyID && !setAside.contains($0.id) }.sorted { $0.id < $1.id }
        var delta = SIMD3<Double>.zero
        delta[axis] = direction.sign * exit
        let full = try await probe([body], against: obstacles, group: [bodyID], direction: direction,
                                   delta: delta, budget: &budget, using: geometry)
        return try await refine([body], against: obstacles, full: full, resolution: resolution, budget: &budget, using: geometry)
    }

    private static func refine(_ moving: [EvaluatedBody], against fixed: [EvaluatedBody], full: Pull, resolution: Double,
                               budget: inout Budget, using geometry: GeometryService) async throws -> Trace {
        let exit = full.distance
        var obstacles = fixed.filter { full.blocked.contains($0.id) || full.unknown.contains($0.id) }
        func through(_ distance: Double) async throws -> Pull {
            var delta = SIMD3<Double>.zero
            delta[full.direction.axis] = full.direction.sign * distance
            var path = try await probe(moving, against: obstacles, group: full.bodies, direction: full.direction,
                                       delta: delta, budget: &budget, using: geometry)
            path.startOffset = full.startOffset
            path.exits = false
            return path
        }
        func result(_ status: Plan.Status, _ low: Double?, _ path: Pull) -> Trace {
            Trace(status: status, exitDistance: exit, clearThrough: low,
                  hitBy: path.blocked.isEmpty ? nil : path.distance, lastProbe: path,
                  probes: budget.probes, exhausted: budget.exhausted)
        }

        // Prefix overlap is monotone even if the part passes completely
        // through an obstacle before the final pose. A pose alone is not.
        var high = full
        if high.blocked.isEmpty && high.unknown.isEmpty { return result(.clear, exit, high) }
        if budget.exhausted { return result(high.blocked.isEmpty ? .unresolved : .blocked, nil, high) }
        let initial = try await through(0)
        if !initial.blocked.isEmpty { return result(.blocked, nil, initial) }
        if !initial.unknown.isEmpty { return result(high.blocked.isEmpty ? .unresolved : .blocked, nil, high) }
        var low = 0.0
        while high.distance - low > resolution, !budget.exhausted {
            let mid = low + (high.distance - low) * 0.5
            guard mid > low, mid < high.distance else { break }
            let path = try await through(mid)
            if !path.blocked.isEmpty {
                high = path
                obstacles.removeAll { !path.blocked.contains($0.id) && !path.unknown.contains($0.id) }
            } else if path.unknown.isEmpty {
                low = mid
            } else if high.blocked.isEmpty {
                high = path
            } else {
                break
            }
        }
        return result(high.blocked.isEmpty ? .unresolved : .blocked, low, high)
    }

    private static func shorter(_ a: [Pull], than b: [Pull]) -> Bool {
        if a.count != b.count { return a.count < b.count }
        return a.reduce(0) { $0 + $1.distance } < b.reduce(0) { $0 + $1.distance }
    }

    private struct Budget {
        var probes = 0, exhausted = false
        mutating func take() -> Bool {
            guard probes < probeLimit else { exhausted = true; return false }
            probes += 1
            return true
        }
    }

    private struct Bounds {
        var lower = SIMD3<Double>(repeating: .infinity)
        var upper = SIMD3<Double>(repeating: -.infinity)
        init(_ bodies: [EvaluatedBody]) throws {
            for body in bodies {
                let box = body.scene.properties
                guard box.solidCount == 1, box.volume.isFinite, box.volume > 0,
                      (0..<3).allSatisfy({ box.minimum[$0].isFinite && box.maximum[$0].isFinite && box.minimum[$0] < box.maximum[$0] }) else {
                    throw GeometryFailure(.invalidInput, "A body in the assembly has invalid bounds.")
                }
                lower = simd_min(lower, box.minimum)
                upper = simd_max(upper, box.maximum)
            }
        }
    }

    /// Sweeping B backwards relative to A covers exactly the same pairs
    /// of points as sweeping A forwards against B. Either operand may
    /// provide the simpler prism. A sampled pose can prove a hit only.
    private static func overlap(_ a: EvaluatedBody, _ sweep: Solid?, _ b: EvaluatedBody,
                                _ delta: SIMD3<Double>, using geometry: GeometryService) async throws -> Bool? {
        let first = a.scene.solid, second = b.scene.solid
        if delta == .zero { return try? await geometry.overlapVolume(between: first, and: second) > 0 }
        if let sweep, let volume = try? await geometry.overlapVolume(between: sweep, and: second) {
            return volume > 0
        }
        try Task.checkCancellation()
        if let reverse = try? await geometry.sliderEnvelope(of: second, travel: -delta),
           let volume = try? await geometry.overlapVolume(between: first, and: reverse) {
            return volume > 0
        }
        let p = a.scene.properties, q = b.scene.properties
        let centers = (q.minimum + q.maximum - p.minimum - p.maximum) * 0.5
        let fraction = simd_clamp(simd_dot(centers, delta) / simd_length_squared(delta), 0, 1)
        try Task.checkCancellation()
        if let moved = try? await geometry.translatedScene(of: a.scene, by: delta * fraction),
           let volume = try? await geometry.overlapVolume(between: moved.solid, and: second), volume > 0 { return true }
        try Task.checkCancellation()
        return nil
    }

    /// Each transition adds one bit, so masks are in topological order.
    /// Keep just the shortest path to each of at most 256 subsets.
    static func search(_ paths: [[Pull]], _ removable: [CADID], allowUnknown: Bool) -> [Pull]? {
        struct Route {
            var pulls: [Pull] = []
            var length = 0.0
            func beats(_ other: Route?) -> Bool {
                guard let other else { return true }
                return pulls.count == other.pulls.count ? length < other.length : pulls.count < other.pulls.count
            }
        }
        var best: Route?
        var routes = [0: Route()]
        for mask in 0..<(1 << removable.count) {
            guard let route = routes[mask], route.pulls.count < (best?.pulls.count ?? Int.max) else { continue }
            let gone = Set(removable.indices.filter { mask & (1 << $0) != 0 }.map { removable[$0] })
            for (index, options) in paths.enumerated() {
                let bit = index == 0 ? 0 : 1 << (index - 1)
                guard mask & bit == 0 else { continue }
                let clear = options.filter { $0.blocked.isSubset(of: gone) && (allowUnknown || $0.unknown.isSubset(of: gone)) }
                guard let step = clear.min(by: { $0.distance < $1.distance }) else { continue }
                let next = Route(pulls: route.pulls + [step], length: route.length + step.distance)
                if index == 0 {
                    if next.beats(best) { best = next }
                } else if next.beats(routes[mask | bit]) {
                    routes[mask | bit] = next
                }
            }
        }
        return best?.pulls
    }
}
