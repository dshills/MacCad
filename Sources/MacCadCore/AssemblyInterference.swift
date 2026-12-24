import Foundation
import Metal
import os
import MacCadSketch
import simd

public enum AssemblyInterference {
    /// Shared solid volume in cubic millimeters.
    public struct Overlap: Equatable, Sendable { public let firstBodyID, secondBodyID: CADID; public let volume: Double }
    /// Measured gap in mm. Shared volumes are reported separately as overlaps.
    public struct Shortfall: Equatable, Sendable { public let firstBodyID, secondBodyID: CADID; public let distance: Double }

    public enum Issue: Equatable, Sendable {
        case unavailableBody(CADID), pairUnverified(first: CADID, second: CADID, reason: String), probeLimit, poseUnavailable(String)
    }

    public struct Report: Equatable, Sendable {
        public let overlaps: [Overlap]; public let shortfalls: [Shortfall]
        public var hasViolation: Bool { !overlaps.isEmpty || !shortfalls.isEmpty }
        public let issues: [Issue]
        public init(overlaps: [Overlap] = [], shortfalls: [Shortfall] = [], issues: [Issue] = []) {
            self.shortfalls = shortfalls; self.overlaps = overlaps; self.issues = issues
        }
        public var isComplete: Bool { issues.isEmpty }
        public var collidingBodyIDs: Set<CADID> { Set(overlaps.flatMap { [$0.firstBodyID, $0.secondBodyID] }) }
    }

    public struct Sample: Equatable, Sendable {
        public let value: Double; public let report: Report
        /// Nil for quick checks and for the final pose.
        public fileprivate(set) var toNext: Coverage?
    }

    public enum Coverage: String, Sendable { case clear, observedOverlap, belowMinimum, unresolved }

    /// The nonrotating branch of a screw drive has a different motion from the shaft.
    struct TravelPose: Sendable {
        let axis: AssemblyAxis; let placements: [CADID: AssemblyRigidPose]
        let translating: Set<CADID>; let axialPosition: Double
    }

    public static let maximumPairProbes = 256, travelSampleCount = 5
    private static let windowBudget = 24

    /// A selected body narrows the distance requirement only.
    struct GapRule: Sendable {
        let minimum: Double; let bodyID: CADID?
        func threshold(_ a: CADID, _ b: CADID) -> Double { bodyID.map { ($0 == a || $0 == b) ? minimum : 0 } ?? minimum }
    }

    /// Supply all native bodies at the pose, including hidden bodies. Check each pair with at least one moving body.
    /// Pass all active body IDs to check the entire assembly at its current pose.
    public static func check(bodies: [EvaluatedBody], moving: Set<CADID>, minimumClearance: Double = 0,
                             using geometry: GeometryService) async throws -> Report {
        try validateClearance(minimumClearance)
        return try await check(bodies: bodies, moving: moving, gapRule: GapRule(minimum: minimumClearance, bodyID: nil), using: geometry)
    }

    private static func check(bodies: [EvaluatedBody], moving: Set<CADID>, gapRule: GapRule,
                              using geometry: GeometryService) async throws -> Report {
        try await check(solids: bodies.map(ProbeBody.init), moving: moving, gapRule: gapRule, using: geometry)
    }

    /// Collision checks need the exact solid and its bounds. Motor poses have no display or picking work to do.
    struct ProbeBody: Sendable {
        let id: CADID; let solid: Solid; let properties: SolidProperties
        init(_ body: EvaluatedBody) { self.init(id: body.id, solid: body.scene.solid, properties: body.scene.properties) }
        init(id: CADID, solid: Solid, properties: SolidProperties) { self.id = id; self.solid = solid; self.properties = properties }
    }

    static func check(solids bodies: [ProbeBody], moving: Set<CADID>, gapRule: GapRule,
                      verifiedStages: [CADID: Int] = [:], using geometry: GeometryService) async throws -> Report {
        try await scan(bodies, moving: moving, gapRule: gapRule, verifiedStages: verifiedStages,
                       limit: maximumPairProbes, using: geometry).report
    }

    /// A single assembled pose has a separate budget from the repeated checks used for playback. Hidden parts participate in both.
    public static let assemblyProbeLimit = 4096
    public struct Survey: Sendable { public let report: Report; public let probes: Int }

    public static func survey(in part: PartEvaluation, involving ids: Set<CADID>, motorFraction: Double? = nil,
                              using geometry: GeometryService) async throws -> Survey {
        try Task.checkCancellation()
        let all = motorFraction == nil && ids.count == part.active.count
        guard !ids.isEmpty, ids.allSatisfy({ part.active[$0] != nil }), part.active.count >= 2 else {
            throw GeometryFailure(.invalidInput, "Choose active bodies in an assembly with at least two parts and a clean rebuild.")
        }
        // Only the full authored pose is shared. A subset may have a different probe order.
        if all, let saved = part.assembledSurvey { return saved }
        guard part.rebuildIssues.isEmpty, Set(part.assembledBodies.map(\.id)) == Set(part.active.keys) else {
            throw GeometryFailure(.invalidInput, "Choose active bodies in an assembly with at least two parts and a clean rebuild.")
        }
        var poses = [CADID: MotorDrive.Motion]()
        if let motorFraction {
            guard (0...1).contains(motorFraction), let drive = part.package.manifest.motorDrive else {
                throw GeometryFailure(.invalidInput, "Choose a position between zero and one on a saved motor drive.")
            }
            poses = try drive.resolve(in: part).pose(at: motorFraction)
        }
        let result = try await surveyPose(in: part, ids: ids, poses: poses, groups: [:], using: geometry)
        if all && result.report.isComplete { part.rememberAssembledSurvey(result) }
        return result
    }

    /// MOD-90. Interference between selected rigid joint groups and the rest of
    /// the assembly at one compound pose. Pairs internal to a group are omitted.
    public static func jointSurvey(in part: PartEvaluation, joints indices: Set<Int>,
                                   channels: SIMD3<Double>, using geometry: GeometryService) async throws -> Survey {
        guard let rig = part.package.manifest.compoundMotion, !indices.isEmpty,
              indices.allSatisfy({ rig.joints.indices.contains($0) }),
              rig.machine == nil, rig.roseEngine == nil, rig.mechanicalScore == nil,
              rig.flexibleMotion == nil, rig.writingBank == nil,
              abs(channels.x) <= 1e9, abs(channels.y) <= 180, (-65...45).contains(channels.z),
              part.rebuildIssues.isEmpty, Set(part.assembledBodies.map(\.id)) == Set(part.active.keys) else {
            throw GeometryFailure(.invalidInput, "Choose active rigid joints and a valid compound pose in a clean assembly.")
        }
        let poses = rig.pose(channels)
        var groups = [CADID:Int]()
        for i in indices {
            let members = rig.joints[i].bodies
            guard !members.isEmpty, members.allSatisfy({ poses[$0] != nil && part.active[$0] != nil }) else {
                throw GeometryFailure(.invalidInput, "Rebuild all selected joint members first.")
            }
            for id in members { groups[id] = i }
        }
        return try await surveyPose(in:part, ids:Set(groups.keys), poses:poses, groups:groups, using:geometry)
    }

    private static func surveyPose(in part: PartEvaluation, ids: Set<CADID>, poses: [CADID:MotorDrive.Motion],
                                   groups: [CADID:Int], using geometry: GeometryService) async throws -> Survey {
        let assembled = part.assembledBodies
        if poses.isEmpty {
            return try await scan(assembled.map(ProbeBody.init), moving: ids, gapRule: GapRule(minimum: 0, bodyID: nil),
                                  verifiedStages: groups, limit: assemblyProbeLimit, using: geometry)
        }
        let requests = assembled.map { body -> (body: EvaluatedBody, motion: MotorDrive.Motion?) in
            if let pose = poses[body.id], pose.transform.rotation != .zero || pose.translation != .zero {
                return (body, pose)
            }
            return (body, nil)
        }
        let bodies = try await geometry.interferencePoses(requests)
        return try await scan(bodies, moving: ids, gapRule: GapRule(minimum: 0, bodyID: nil), verifiedStages: groups,
                              limit: assemblyProbeLimit, using: geometry)
    }

    private typealias Candidate = (movingIdx: Int, otherIdx: Int, first: Int, second: Int, minimum: Double)
    private typealias Pair = (first: Int, second: Int, minimum: Double)

    // Use the same ordered bit rows as Metal without sorting a potentially
    // quadratic set of pairs. A direct row scan is cheaper for a few movers.
    private static func sweepMask(_ boxes: [Box], active: [Bool], moving: Int, minimum: Double) throws -> [UInt32]? {
        guard boxes.count >= 32, moving > 4 else { return nil }
        let width = (boxes.count + 31) / 32
        // Limit scratch space to 2 MiB. Larger assemblies use the streaming scan.
        guard boxes.count <= (2 * 1024 * 1024 / MemoryLayout<UInt32>.stride) / width else { return nil }
        var bits = [UInt32](repeating: 0, count: boxes.count * width)
        var minCorner = boxes[0].0, maxCorner = boxes[0].1
        for box in boxes.dropFirst() {
            minCorner = simd_min(minCorner, box.0)
            maxCorner = simd_max(maxCorner, box.1)
        }
        let span = maxCorner - minCorner
        let axis = span.x >= span.y ? (span.x >= span.z ? 0 : 2) : (span.y >= span.z ? 1 : 2)
        let order = boxes.indices.sorted { a, b in
            let la = boxes[a].0[axis], lb = boxes[b].0[axis]
            return la != lb ? la < lb : a < b
        }
        let pad = minimum > 0 ? minimum + 1e-9 : 0.0
        for p in order.indices {
            try Task.checkCancellation()
            let i = order[p]
            let (lowI, highI) = boxes[i]
            let limitCoord = highI[axis] + pad
            var q = p + 1
            while q < order.count {
                let j = order[q]
                let (lowJ, highJ) = boxes[j]
                if pad == 0 ? lowJ[axis] >= limitCoord : lowJ[axis] > limitCoord { break }
                q += 1
                guard active[i] || active[j] else { continue }
                guard needsProbe(lowI, highI, lowJ, highJ, minimum) else { continue }
                let outer = active[i] && (!active[j] || i < j) ? i : j
                let inner = outer == i ? j : i
                bits[outer * width + inner / 32] |= UInt32(1) << (inner % 32)
            }
        }
        return bits
    }

    private static func scan(_ bodies: [ProbeBody], moving: Set<CADID>, gapRule: GapRule, verifiedStages: [CADID: Int],
                             limit: Int, using geometry: GeometryService) async throws -> Survey {
        try Task.checkCancellation()
        guard !moving.isEmpty else { return Survey(report: Report(), probes: 0) }

        let bodyIDs = Set(bodies.map(\.id))
        var unavailable = moving.subtracting(bodyIDs)
        if let id = gapRule.bodyID, !bodyIDs.contains(id) { unavailable.insert(id) }
        let eligible = bodies.filter { body in
            guard hasUsableBounds(body.properties) else {
                unavailable.insert(body.id)
                return false
            }
            return true
        }
        var issues = unavailable.sorted().map(Issue.unavailableBody)
        var overlaps: [Overlap] = [], shortfalls: [Shortfall] = []
        let active = eligible.map { moving.contains($0.id) }
        let allActive = active.allSatisfy { $0 }
        let stages = eligible.map { verifiedStages[$0.id] }
        let boxes = eligible.map { ($0.properties.minimum, $0.properties.maximum) }
        let activeCount = active.count(where: { $0 })
        var mask = try await broadPhase(boxes, moving: activeCount, minimum: gapRule.minimum, budget: .shared)
        let useRadial = eligible.count * (eligible.count - 1) / 2 > maximumPairProbes
        if mask == nil {
            mask = try sweepMask(boxes, active: active, moving: activeCount, minimum: gapRule.minimum)
        }
        // Stream a bounded prefix through the radial screen. It may discard
        // candidates, so only stop after witnessing an extra surviving pair.
        let batchSize = limit + 1
        var candidates = [Candidate](), pairs = [Pair]()
        var radial = RadialScreen()
        var truncated = false
        scan: for index in eligible.indices where active[index] {
            try Task.checkCancellation()
            let movingBody = eligible[index]
            let (low, high) = boxes[index]
            let start = allActive ? index + 1 : 0
            var row = CandidateRow(start: start, count: boxes.count, index: index, mask: mask)
            while let otherIndex = row.next() {
                if otherIndex <= index && active[otherIndex] { continue }
                let (a, b) = boxes[otherIndex]
                // Recheck every candidate in Double, preserving the original survey and probe budget.
                guard needsProbe(low, high, a, b, gapRule.minimum) else { continue }
                if let stage = stages[index], stages[otherIndex] == stage { continue }
                let otherBody = eligible[otherIndex]
                guard otherBody.id != movingBody.id else { continue }
                let minimum = gapRule.threshold(movingBody.id, otherBody.id)
                if minimum != gapRule.minimum && !needsProbe(low, high, a, b, minimum) { continue }
                let candidate: Candidate = (index, otherIndex, min(index, otherIndex), max(index, otherIndex), minimum)
                if !useRadial {
                    if pairs.count == limit { truncated = true; break scan }
                    pairs.append((candidate.first, candidate.second, minimum))
                    continue
                }
                candidates.append(candidate)
                if candidates.count == batchSize {
                    truncated = try await radial.filter(candidates, eligible: eligible, pairs: &pairs, limit: limit, using: geometry)
                    candidates.removeAll(keepingCapacity: true)
                    if truncated { break scan }
                }
            }
        }
        if !candidates.isEmpty {
            truncated = try await radial.filter(candidates, eligible: eligible, pairs: &pairs, limit: limit, using: geometry)
        }

        // Submit zero-gap pairs in one worker hop. Only cache misses reach the kernel.
        let zeroGapSolids = pairs.filter { $0.minimum == 0 }.map { (eligible[$0.first].solid, eligible[$0.second].solid) }
        var measured = try await geometry.overlapVolumes(zeroGapSolids).makeIterator()
        for pair in pairs {
            let first = eligible[pair.first], second = eligible[pair.second], minimumClearance = pair.minimum
            do {
                let volume: Double
                if minimumClearance > 0 {
                    let gap = try await geometry.clearance(between: first.solid, and: second.solid,
                                                           includeOverlapMesh: false)
                    guard gap.distance.isFinite, gap.distance >= 0 else {
                        issues.append(.pairUnverified(first: first.id, second: second.id, reason: "Invalid clearance."))
                        continue
                    }
                    volume = gap.overlapVolume
                    if volume == 0, gap.fallsBelow(minimumClearance) {
                        shortfalls.append(.init(firstBodyID: first.id, secondBodyID: second.id, distance: gap.distance))
                    }
                } else {
                    guard let result = measured.next() else {
                        throw GeometryFailure(.kernel, "Missing overlap measurement.")
                    }
                    volume = try result.get()
                }
                try Task.checkCancellation()
                guard volume.isFinite, volume >= 0 else {
                    issues.append(.pairUnverified(first: first.id, second: second.id, reason: "OCCT returned an invalid overlap volume."))
                    continue
                }
                if volume > 0 { overlaps.append(Overlap(firstBodyID: first.id, secondBodyID: second.id, volume: volume)) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                issues.append(.pairUnverified(first: first.id, second: second.id, reason: error.localizedDescription))
            }
        }
        try Task.checkCancellation()
        if truncated { issues.append(.probeLimit) }
        return Survey(report: Report(overlaps: overlaps, shortfalls: shortfalls, issues: issues), probes: pairs.count)
    }

    /// For a pin in a bore, or one ring inside another, the boxes can overlap
    /// even when the solids have disjoint radial ranges. Batch unique outer and
    /// inner queries in parallel, then replay the exact bounded budget in order.
    private struct RadialScreen {
        private struct Key: Hashable {
            let body: CADID
            let origin: SIMD3<Double>
            let axis: Int
        }

        private struct Probe {
            let innerKey, outerKey: Key
            let inner, outer: Solid
        }
        private var ranges = [Key: ClosedRange<Double>]()

        private static func probeGeometry(_ a: ProbeBody, _ b: ProbeBody) -> Probe? {
            let p = a.properties, q = b.properties
            let ratio = (p.maximum - p.minimum) / (q.maximum - q.minimum)
            var best = 1.0, axis = 0, firstInside = true
            for i in 0..<3 {
                let x = ratio[(i + 1) % 3], y = ratio[(i + 2) % 3]
                if min(x, y) > best { best = min(x, y); axis = i; firstInside = false }
                if 1 / max(x, y) > best { best = 1 / max(x, y); axis = i; firstInside = true }
            }
            guard best > 1 else { return nil }
            let (inner, outer) = firstInside ? (a, b) : (b, a)
            let bounds = inner.properties
            var origin = (bounds.minimum + bounds.maximum) * 0.5
            origin[axis] = 0
            return Probe(innerKey: Key(body: inner.id, origin: origin, axis: axis),
                         outerKey: Key(body: outer.id, origin: origin, axis: axis),
                         inner: inner.solid, outer: outer.solid)
        }

        private static func axisLine(origin: SIMD3<Double>, axis: Int) -> AssemblyAxis {
            var direction = SIMD3<Double>.zero
            direction[axis] = 1
            return AssemblyAxis(origin: origin, direction: direction)
        }

        mutating func filter(_ candidates: [Candidate], eligible: [ProbeBody], pairs: inout [Pair],
                             limit: Int, using geometry: GeometryService) async throws -> Bool {
            try Task.checkCancellation()
            let budget = 2 * maximumPairProbes
            let unknown = 0...Double.infinity
            let probes = candidates.map { Self.probeGeometry(eligible[$0.movingIdx], eligible[$0.otherIdx]) }

            var outerKeys = [Key](), outerQueries = [(solid: Solid, axis: AssemblyAxis)]()
            var seenOuter = Set<Key>()
            for probe in probes {
                guard let probe, seenOuter.count < budget - ranges.count else { continue }
                let key = probe.outerKey
                if ranges[key] == nil && seenOuter.insert(key).inserted {
                    outerKeys.append(key)
                    outerQueries.append((probe.outer, Self.axisLine(origin: key.origin, axis: key.axis)))
                }
            }
            var fetched = [Key: ClosedRange<Double>](minimumCapacity: outerKeys.count)
            if !outerQueries.isEmpty {
                let results = try await geometry.hingeRadiiBatch(outerQueries)
                for (key, range) in zip(outerKeys, results) { fetched[key] = range ?? unknown }
            }

            var innerKeys = [Key](), innerQueries = [(solid: Solid, axis: AssemblyAxis)]()
            var seenInner = Set<Key>()
            for (candidate, probe) in zip(candidates, probes) {
                guard let probe, seenInner.count < budget - ranges.count else { continue }
                let hole = ranges[probe.outerKey] ?? fetched[probe.outerKey] ?? unknown
                guard hole.lowerBound > candidate.minimum else { continue }
                let key = probe.innerKey
                if ranges[key] == nil && fetched[key] == nil && seenInner.insert(key).inserted {
                    innerKeys.append(key)
                    innerQueries.append((probe.inner, Self.axisLine(origin: key.origin, axis: key.axis)))
                }
            }
            if !innerQueries.isEmpty {
                let results = try await geometry.hingeRadiiBatch(innerQueries)
                for (key, range) in zip(innerKeys, results) { fetched[key] = range ?? unknown }
            }

            // Replay exact sequential budget semantics and probe limit.
            func radii(_ key: Key) -> ClosedRange<Double> {
                if let range = ranges[key] { return range }
                guard ranges.count < budget else { return unknown }
                let range = fetched[key] ?? unknown
                ranges[key] = range
                return range
            }
            for (candidate, probe) in zip(candidates, probes) {
                if let probe {
                    let hole = radii(probe.outerKey)
                    if hole.lowerBound > candidate.minimum {
                        let stock = radii(probe.innerKey)
                        if hole.lowerBound > stock.upperBound + candidate.minimum { continue }
                    }
                }
                guard pairs.count < limit else { return true }
                pairs.append((candidate.first, candidate.second, candidate.minimum))
            }
            return false
        }
    }

    public enum TravelSampling: Sendable {
        case quick
        /// Pure translation of the entire moving set. All other bodies remain stationary.
        case linear
        /// Angles in radians. A screw drive can also translate its nut.
        case angular
        /// The whole moving branch rotates and advances along the same axis.
        case helical
    }

    /// Freeze all other controls and solve a single joint or screw against a fixed model.
    public static func checkTravel(_ id: CADID, in before: PartEvaluation, baseline: AssemblyConfiguration,
                                   configuration prepared: AssemblyConfiguration, adaptive: Bool, minimumClearance: Double = 0,
                                   clearanceBodyID: CADID? = nil, coordinate: AssemblyJoint.Axis? = nil,
                                   using service: GeometryService) async throws -> [Sample] {
        if let clearanceBodyID, !before.bodies.contains(where: { $0.id == clearanceBodyID }) {
            throw GeometryFailure(.invalidInput, "Choose an active body for the minimum gap.")
        }
        let sampling: TravelSampling
        let axialPosition: @Sendable (Double) throws -> Double
        let start: Double, end: Double, moving: Set<CADID>, translating: Set<CADID>
        let configurationAt: @Sendable (Double) throws -> AssemblyConfiguration
        if let index = prepared.drives.firstIndex(where: { $0.id == id }) {
            guard coordinate == nil else { throw SketchError.invalid("A screw drive has only one coordinate.") }
            let drive = prepared.drives[index]
            sampling = adaptive ? .angular : .quick
            let travel = try drive.travel(in: before)
            axialPosition = { try travel.nutPosition(for: $0) }
            start = baseline.drives.first(where: { $0.id == id })?.angle ?? 0
            end = drive.angle
            moving = AssemblyJoint.movingBodies(for: drive, with: prepared, in: before)
            translating = AssemblyJoint.movingBodies(from: drive.nut.bodyID, with: prepared, in: before)
            configurationAt = { value in
                var sample = prepared
                sample.drives[index] = try drive.withAngle(value)
                return sample
            }
        } else if let index = prepared.joints.firstIndex(where: { $0.id == id }), prepared.joints[index].kind.hasTravel {
            let joint = prepared.joints[index]
            let angular = coordinate?.isAngular ?? joint.kind.isAngular
            let travel = try joint.coordinate(coordinate)
            if !adaptive { sampling = .quick }
            else if joint.kind == .helical { sampling = .helical }
            else { sampling = angular ? .angular : .linear }
            axialPosition = { angular ? (coordinate == nil ? joint.axialOffset(at: $0) : 0) : $0 }
            let saved = try baseline.joints.first(where: { $0.id == id && $0.kind == joint.kind })?.coordinate(coordinate).position ?? 0
            start = min(travel.maximum, max(travel.minimum, saved))
            end = travel.position
            moving = AssemblyJoint.movingBodies(from: joint.child.bodyID, with: prepared, in: before)
            translating = []
            configurationAt = { value in
                var sample = prepared
                sample.joints[index] = try joint.withPosition(value, on: coordinate)
                return sample
            }
        } else {
            throw SketchError.invalid("Choose a moving joint or screw drive to check travel.")
        }
        // The proposed joints are solved afresh at each station, but the
        // authored solids are shared by every station of this travel check.
        let rebuildIssue = before.featureRebuildIssue
        return try await checkMotion(from: start, to: end, moving: moving, sampling: sampling,
                                     gapRule: GapRule(minimum: minimumClearance, bodyID: clearanceBodyID), using: service) { value in
            if let rebuildIssue { throw SketchError.invalid(rebuildIssue) }
            let sample = try configurationAt(value)
            let result = try await AssemblyJoint.solve(sample.joints, drives: sample.drives, in: before, using: service)
            let placementIssues = Array(result.diagnostics.values) + Array(result.fittedDiagnostics.values)
                + Array(result.screwDriveDiagnostics.values)
            if let failure = placementIssues.min() { throw SketchError.invalid(failure) }
            guard let axis = result.motionAxis(for: id, coordinate: coordinate) else { throw SketchError.invalid("Missing motion axis.") }
            return (before.bodies.map { result.bodies[$0.id] ?? $0 },
                    TravelPose(axis: axis, placements: result.placements, translating: translating,
                               axialPosition: try axialPosition(value)))
        }
    }

    /// A general body provider cannot establish a motion law between poses.
    public static func checkTravel(from start: Double, to end: Double, moving: Set<CADID>,
                                   sampling: TravelSampling = .quick, minimumClearance: Double = 0, using geometry: GeometryService,
                                   bodiesAt: @Sendable (Double) async throws -> [EvaluatedBody]) async throws -> [Sample] {
        try await checkMotion(from: start, to: end, moving: moving, sampling: sampling,
                              gapRule: GapRule(minimum: minimumClearance, bodyID: nil), using: geometry) { value in
            (try await bodiesAt(value), nil)
        }
    }

    /// The pose provider must vary only the specified motion. A linear motion translates
    /// every moving solid. An angular motion needs a fixed pivot and axis for certification.
    static func checkMotion(from start: Double, to end: Double, moving: Set<CADID>,
                            sampling: TravelSampling, gapRule: GapRule = GapRule(minimum: 0, bodyID: nil), using geometry: GeometryService,
                            poseAt: @Sendable (Double) async throws -> ([EvaluatedBody], TravelPose?)) async throws -> [Sample] {
        try Task.checkCancellation()
        try validateClearance(gapRule.minimum)
        if gapRule.bodyID != nil, gapRule.minimum == 0 {
            throw GeometryFailure(.invalidInput, "A body-specific clearance check requires a positive minimum gap.")
        }
        guard start.isFinite, end.isFinite, start != end else {
            throw GeometryFailure(.invalidInput, "Choose two distinct finite positions to check travel.")
        }

        var initial: [CADID: SolidProperties] = [:], final: [CADID: SolidProperties] = [:]
        var poses: [Double: BoundsPose] = [:]
        func probe(_ value: Double) async throws -> Sample {
            try Task.checkCancellation()
            let report: Report
            do {
                let (bodies, pose) = try await poseAt(value)
                report = try await check(bodies: bodies, moving: moving, gapRule: gapRule, using: geometry)
                if let pose, sampling != .quick, report.isComplete, !report.hasViolation {
                    poses[value] = BoundsPose(bodies, pose, moving: moving, sampling: sampling)
                }
                if sampling == .linear, value == start || value == end {
                    for body in bodies where hasUsableBounds(body.scene.properties) {
                        if value == start { initial[body.id] = body.scene.properties }
                        else { final[body.id] = body.scene.properties }
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                report = Report(issues: [.poseUnavailable(error.localizedDescription)])
            }
            return Sample(value: value, report: report)
        }

        func position(_ fraction: Double) -> Double { (1 - fraction) * start + fraction * end }
        var samples: [Sample] = []
        let last = travelSampleCount - 1
        for index in 0...last {
            samples.append(try await probe(position(Double(index) / Double(last))))
        }
        guard sampling != .quick else { return samples }

        var fractions: [Double] = []
        if sampling == .linear {
            // Bound native work separately from the broad phase. Prioritize the middle of
            // each candidate window before filling in the quarters for non-box solids.
            var windows: [ClosedRange<Double>] = []
            let fixed = initial.filter { !moving.contains($0.key) }
            for id in moving {
                guard let a = initial[id], let b = final[id] else { continue }
                for (fixedID, obstacle) in fixed {
                    try Task.checkCancellation()
                    let minimumClearance = gapRule.threshold(id, fixedID)
                    guard let window = translationWindow(from: a, to: b, against: obstacle, margin: minimumClearance),
                          !windows.contains(window) else { continue }
                    // Prefer earlier encounters over body-ID order if the budget fills.
                    let insertion = windows.firstIndex {
                        ($0.lowerBound, $0.upperBound) > (window.lowerBound, window.upperBound)
                    } ?? windows.count
                    guard insertion < windowBudget else { continue }
                    windows.insert(window, at: insertion)
                    if windows.count > windowBudget { windows.removeLast() }
                }
            }
            for fraction in [0.5, 0.25, 0.75] {
                fractions += windows.map { $0.lowerBound + fraction * ($0.upperBound - $0.lowerBound) }
            }
        } else {
            // Add interleaved stations on large swings. Offset the second pass on long
            // screw drives to avoid repeatedly testing the same shaft orientation.
            fractions = [0.125, 0.375, 0.625, 0.875]
            if abs(end - start) > .pi / 2 {
                let phase = abs(end - start) > 2 * .pi ? 0.381966 : 0.5
                fractions += (0..<8).map { (Double($0) + phase) / 8 }
            }
        }

        var proposed = Set(samples.map(\.value))
        var candidates = fractions.map(position).filter { proposed.insert($0).inserted }
        var coverage: [Double: Coverage] = [:]
        // A short rail or an oblique stop can generate many bounding-box
        // windows in an already safe interval. Try the whole interval once
        // before solving more poses. Preserve the refinement budget if a
        // coarse sweep meets an obstacle or needs an interior witness.
        if sampling == .linear, !candidates.isEmpty, poses.count == travelSampleCount {
            var allowance = 32
            for (a, b) in zip(samples, samples.dropFirst()) {
                let span = min(a.value, b.value)...max(a.value, b.value)
                guard allowance > 0, candidates.contains(where: span.contains),
                      let first = poses[a.value], let last = poses[b.value] else { continue }
                var station: Double?
                let result = try await first.coverage(to: last, delta: b.value - a.value, gapRule: gapRule,
                                                      station: &station, remaining: &allowance, using: geometry)
                if result == .clear {
                    coverage[a.value] = .clear
                    candidates.removeAll(where: span.contains)
                }
            }
        }
        for value in candidates.prefix(windowBudget) {
            samples.append(try await probe(value))
        }
        func precedes(_ lhs: Sample, _ rhs: Sample) -> Bool { start < end ? lhs.value < rhs.value : lhs.value > rhs.value }
        samples.sort(by: precedes)
        var visited = Set(samples.map(\.value))
        // Breadth first so one permanently touching pair cannot monopolize the
        // search. Exact distances and subdivisions have separate work limits.
        var remainingDistances = 64, remainingSplits = 16
        func evaluate(_ a: Sample, _ b: Sample) async throws -> (coverage: Coverage, station: Double?) {
            if !a.report.overlaps.isEmpty || !b.report.overlaps.isEmpty { return (.observedOverlap, nil) }
            if !a.report.shortfalls.isEmpty || !b.report.shortfalls.isEmpty { return (.belowMinimum, nil) }
            guard let start = poses[a.value], let end = poses[b.value] else { return (.unresolved, nil) }
            var station: Double?
            let result = try await start.coverage(to: end, delta: b.value - a.value, gapRule: gapRule,
                                                  station: &station, remaining: &remainingDistances, using: geometry)
            return (result, station)
        }
        let tolerance = sampling == .linear ? 0.001 : Double.pi / 3600
        var pending = zip(samples, samples.dropFirst()).filter { coverage[$0.0.value] == nil }
        while let (a, b) = pending.first {
            try Task.checkCancellation()
            pending.removeFirst()
            let (result, station) = try await evaluate(a, b)
            let middle = station.map { a.value + $0 * (b.value - a.value) } ?? (0.5 * a.value + 0.5 * b.value)
            if result == .unresolved, poses[a.value] != nil, poses[b.value] != nil,
               remainingDistances > 0, remainingSplits > 0, station != nil || abs(b.value - a.value) > tolerance,
               visited.insert(middle).inserted {
                remainingSplits -= 1
                let sample = try await probe(middle)
                samples.append(sample)
                pending.append((a, sample))
                pending.append((sample, b))
            } else { coverage[a.value] = result }
        }
        samples.sort(by: precedes)
        if let first = samples.firstIndex(where: { $0.report.hasViolation }), first > 0,
           samples[first - 1].report.isComplete {
            var clear = samples[first - 1].value, overlapping = samples[first].value
            coverage[clear] = nil
            // A multi-turn drive can span thousands of degrees between coarse
            // stations. Refine to the same stop tolerance as a short gesture.
            for _ in 0..<28 {
                guard abs(overlapping - clear) > tolerance else { break }
                let midpoint = 0.5 * clear + 0.5 * overlapping
                guard midpoint != clear, midpoint != overlapping else { break }
                let sample = try await probe(midpoint)
                samples.append(sample)
                if sample.report.hasViolation { overlapping = midpoint }
                else if sample.report.isComplete { clear = midpoint }
                else { break }
            }
            samples.sort(by: precedes)
        }
        for index in samples.indices.dropLast() {
            let a = samples[index]
            if let known = coverage[a.value] { samples[index].toNext = known }
            else { samples[index].toNext = try await evaluate(a, samples[index + 1]).coverage }
        }
        try Task.checkCancellation()
        return samples
    }

    public static func travelCoverage(_ samples: [Sample]) -> Coverage? {
        guard samples.first?.toNext != nil else { return nil }
        if samples.contains(where: { !$0.report.overlaps.isEmpty }) { return .observedOverlap }
        if samples.contains(where: { !$0.report.shortfalls.isEmpty }) { return .belowMinimum }
        return samples.allSatisfy(\.report.isComplete) && samples.dropLast().allSatisfy { $0.toNext == .clear }
            ? .clear : .unresolved
    }

    private struct BoundsPose {
        enum Motion { case fixed, translate, rotate, helical }
        struct Body {
            let version: BodyVersion, solid: Solid, bounds: SolidProperties, motion: Motion, indexCount: Int
            let placement: AssemblyRigidPose
        }
        struct Sweep {
            let body: Body, minimum: SIMD3<Double>, maximum: SIMD3<Double>, displacement: Double
        }
        let bodies: [Body], axis: AssemblyAxis, axialPosition: Double

        init?(_ solids: [EvaluatedBody], _ pose: TravelPose, moving: Set<CADID>, sampling: TravelSampling) {
            guard moving.isSubset(of: pose.placements.keys), pose.translating.isSubset(of: moving),
                  abs(simd_length(pose.axis.direction) - 1) < 1e-10, pose.axialPosition.isFinite else { return nil }
            axis = pose.axis
            axialPosition = pose.axialPosition
            bodies = solids.map { body in
                let translates = sampling == .linear || pose.translating.contains(body.id)
                let motion: Motion = sampling == .helical ? .helical : (translates ? .translate : .rotate)
                return Body(version: body.version, solid: body.scene.solid, bounds: body.scene.properties,
                            motion: moving.contains(body.id) ? motion : .fixed,
                            indexCount: body.scene.mesh.indices.count, placement: pose.placements[body.id] ?? .identity)
            }
        }

        func sweep(_ a: Body, _ b: Body, delta: Double, travel: Double) -> Sweep? {
            guard a.version == b.version, a.motion == b.motion else { return nil }
            var pad = SIMD3<Double>.zero
            let displacement: Double, expected: AssemblyRigidPose
            switch a.motion {
            case .fixed:
                displacement = 0
                expected = a.placement
            case .translate:
                displacement = abs(travel)
                expected = .init(rotation: a.placement.rotation,
                                 translation: a.placement.translation + travel * axis.direction)
            case .rotate, .helical:
                let span = abs(delta)
                let u = simd_normalize(axis.direction)
                let spin = simd_quatd(angle: delta, axis: u)
                // Linear axial advance adds no curvature to the chord bound.
                // It does contribute to the displacement bound used for gap checks.
                let advance = a.motion == .helical ? travel : 0
                expected = .init(rotation: spin * a.placement.rotation,
                                 translation: axis.origin + spin.act(a.placement.translation - axis.origin) + advance * u)
                let radius = simd_length(simd_max(simd_abs(a.bounds.minimum - axis.origin),
                                                  simd_abs(a.bounds.maximum - axis.origin)))
                // At each coordinate the arc deviates from its endpoint chord by
                // at most max |second derivative| * span² / 8. The projection
                // factor is zero along a coordinate-aligned rotation axis.
                let projection = SIMD3(hypot(u.y, u.z), hypot(u.x, u.z), hypot(u.x, u.y))
                pad = projection * (radius * span * span / 8)
                displacement = hypot(radius * min(2, span), advance)
            }
            // A descendant outside the expected rigid branch invalidates the
            // motion bound. Account for the two equivalent quaternion signs.
            let q = expected.rotation.vector, actual = b.placement.rotation.vector
            guard displacement.isFinite, (0..<3).allSatisfy({ pad[$0].isFinite }),
                  simd_distance(expected.translation, b.placement.translation) < 1e-7,
                  min(simd_distance(q, actual), simd_distance(-q, actual)) < 1e-10 else { return nil }
            return Sweep(body: a, minimum: simd_min(a.bounds.minimum, b.bounds.minimum) - pad,
                         maximum: simd_max(a.bounds.maximum, b.bounds.maximum) + pad, displacement: displacement)
        }

        func coverage(to end: Self, delta: Double, gapRule: GapRule, station: inout Double?, remaining: inout Int,
                      using geometry: GeometryService) async throws -> Coverage {
            guard bodies.count == end.bodies.count, axis.origin == end.axis.origin,
                  axis.direction == end.axis.direction else { return .unresolved }
            let travel = end.axialPosition - axialPosition
            let bounds = zip(bodies, end.bodies).compactMap { sweep($0, $1, delta: delta, travel: travel) }
            guard bounds.count == bodies.count else { return .unresolved }
            var radialBounds: [Int: ClosedRange<Double>] = [:]
            func radii(_ index: Int) async throws -> ClosedRange<Double> {
                if let known = radialBounds[index] { return known }
                let range = try await geometry.hingeRadii(bounds[index].body.solid, about: axis) ?? (0...Double.infinity)
                radialBounds[index] = range
                return range
            }
            var symmetry: [Int: Bool] = [:]
            func invariant(_ index: Int) async throws -> Bool {
                if let known = symmetry[index] { return known }
                let result = try await geometry.isRotationInvariant(bounds[index].body.solid, about: axis)
                symmetry[index] = result
                return result
            }
            for (index, a) in bounds.enumerated() where a.body.motion != .fixed {
                var triedSweep = false
                var envelope: Solid?
                for (other, b) in bounds.enumerated() where a.body.motion != b.body.motion {
                    try Task.checkCancellation()
                    if other < index && b.body.motion != .fixed { continue }
                    let minimumClearance = gapRule.threshold(a.body.version.bodyId, b.body.version.bodyId)
                    guard needsProbe(a.minimum, a.maximum, b.minimum, b.maximum, minimumClearance) else { continue }
                    // A rotation relative to an invariant body preserves the
                    // measured endpoint gap. Never apply this to a translating nut.
                    if a.body.motion == .rotate, b.body.motion == .fixed {
                        if try await invariant(index) { continue }
                        if try await invariant(other) { continue }
                        // Both endpoints are verified. Probe any interior
                        // minimum against a pin, race or extruded stop.
                        if let fraction = try await geometry.pinOrbitStation(a.body.solid, past: b.body.solid,
                                                                            about: axis, radians: delta) {
                            if fraction == 0 { continue }
                            station = fraction
                            return .unresolved
                        }
                    }
                    // Helical advance preserves radius but can change the gap to
                    // a rotationally invariant stop. Only reuse the radial test.
                    if (a.body.motion == .rotate || a.body.motion == .helical), b.body.motion == .fixed {
                        let left = try await radii(index), right = try await radii(other)
                        if max(left.lowerBound - right.upperBound, right.lowerBound - left.upperBound) > minimumClearance {
                            continue
                        }
                    }
                    // A shoe bearing on a flat arm can spin without opening
                    // a gap. Only pure rotation preserves both axial spans.
                    // Allow cap-placement roundoff at contact, never credit
                    // that roundoff toward a requested positive clearance.
                    if a.body.motion == .rotate, b.body.motion == .fixed,
                       let gap = try await geometry.prismAxialGap(a.body.solid, b.body.solid, direction: axis.direction),
                       gap >= -1e-12,
                       !BodyClearance.fallsBelow(minimumClearance, distance: max(0, gap), magnitude: abs(gap)) {
                        continue
                    }
                    // Parallel round stocks can approach on a diagonal.
                    // A transverse pin can also cross a general extrusion.
                    // Probe the closest pose between broad-phase samples.
                    if a.body.motion == .translate, b.body.motion == .fixed,
                       let fraction = try await geometry.pinSlideStation(a.body.solid, past: b.body.solid,
                                                                        travel: travel * axis.direction) {
                        if fraction == 0 { continue }
                        station = fraction
                        return .unresolved
                    }
                    // Mesh complexity only limits work. The distance comes from
                    // the native solids, never from the display tessellation.
                    remaining -= 1 + (a.body.indexCount + b.body.indexCount) / 1000
                    guard remaining >= 0 else { return .unresolved }
                    do {
                        // Against a stationary obstacle a straight prism's whole
                        // stroke can be checked at once, even inside a long bore.
                        if !triedSweep, a.body.motion == .translate, b.body.motion == .fixed, abs(travel) > 1e-6 {
                            triedSweep = true
                            envelope = try await geometry.sliderEnvelope(of: a.body.solid, travel: travel * axis.direction)
                        }
                        let swept = b.body.motion == .fixed ? envelope : nil
                        let gap = try await geometry.stlShellRelation(between: swept ?? a.body.solid, and: b.body.solid)
                        guard gap.overlap == 0, gap.distance.isFinite, gap.distance > 1e-6 else { return .unresolved }
                        if swept != nil {
                            // A native gap to the complete sweep uses the same
                            // nominal threshold as a gap measured at a pose.
                            let magnitude = simd_reduce_max(simd_max(simd_max(simd_abs(a.minimum), simd_abs(a.maximum)),
                                                                     simd_max(simd_abs(b.minimum), simd_abs(b.maximum))))
                            if BodyClearance.fallsBelow(minimumClearance, distance: gap.distance, magnitude: magnitude) {
                                return .unresolved
                            }
                        } else if gap.distance <= minimumClearance + a.displacement + b.displacement + 1e-6 {
                            return .unresolved
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try Task.checkCancellation()
                        return .unresolved
                    }
                }
            }
            return .clear
        }
    }

    /// Each side of a translating box is affine in the travel fraction. Intersect
    /// its six strict overlap inequalities to narrow even a very brief encounter.
    private static func translationWindow(from a: SolidProperties, to b: SolidProperties,
                                          against fixed: SolidProperties, margin: Double) -> ClosedRange<Double>? {
        var lower = 0.0, upper = 1.0
        func requirePositive(_ start: Double, _ end: Double) -> Bool {
            let start = start + margin, end = end + margin
            if start <= 0 && end <= 0 { return false }
            if start <= 0 { lower = max(lower, start / (start - end)) }
            if end <= 0 { upper = min(upper, start / (start - end)) }
            return lower < upper
        }
        for axis in 0..<3 {
            guard requirePositive(a.maximum[axis] - fixed.minimum[axis], b.maximum[axis] - fixed.minimum[axis]),
                  requirePositive(fixed.maximum[axis] - a.minimum[axis], fixed.maximum[axis] - b.minimum[axis]) else { return nil }
        }
        return lower...upper
    }

    static func hasUsableBounds(_ properties: SolidProperties) -> Bool {
        properties.solidCount == 1 && properties.volume.isFinite && properties.volume > 0 && (0..<3).allSatisfy { axis in
            properties.minimum[axis].isFinite && properties.maximum[axis].isFinite
                && properties.minimum[axis] < properties.maximum[axis]
        }
    }

    private static func validateClearance(_ value: Double) throws {
        guard value.isFinite && value >= 0 else {
            throw GeometryFailure(.invalidInput, "Enter a finite, nonnegative minimum gap.")
        }
    }

    /// Distance between enclosing boxes is a lower bound for every contained pose.
    typealias Box = (SIMD3<Double>, SIMD3<Double>)

    // One 32-bit word per block of neighbors. A nil mask means the CPU
    // must examine every pair. Both paths visit the same indices in order.
    struct CandidateRow {
        private let mask: [UInt32]?; private let row, count: Int; private var cursor: Int; private var bits: UInt32 = 0

        init(start: Int, count: Int, index: Int, mask: [UInt32]?) {
            self.mask = mask; self.count = count; row = index * ((count + 31) / 32); cursor = start
            if let mask, start < count {
                bits = mask[row + start / 32] & (UInt32.max << (start % 32))
                cursor = (start / 32 + 1) * 32
            }
        }

        mutating func next() -> Int? {
            guard let mask else { guard cursor < count else { return nil }; defer { cursor += 1 }; return cursor }
            while bits == 0 { guard cursor < count else { return nil }; bits = mask[row + cursor / 32]; cursor += 32 }
            let index = cursor - 32 + bits.trailingZeroBitCount; bits &= bits - 1
            return index < count ? index : nil
        }
    }

    // The app ships the kernel. Headless core clients without the app's Metal library retain the exact CPU path.
    private final class Screening: Sendable {
        static let shared = Screening()
        let pipeline: MTLComputePipelineState; let queue: MTLCommandQueue

        private init?() {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let library = try? device.makeDefaultLibrary(bundle: .main),
                  let kernel = library.makeFunction(name: "assemblyBroadPhase"),
                  let pipeline = try? device.makeComputePipelineState(function: kernel),
                  pipeline.threadExecutionWidth == 32, let queue = device.makeCommandQueue() else { return nil }
            self.pipeline = pipeline; self.queue = queue
        }
    }

    // A full-resolution render can occupy the device longer than a CPU
    // scan. Bound the wait and avoid submitting more work during that burst.
    // The command buffer retains its resources until the GPU really finishes.
    final class ScreeningBudget: Sendable {
        static let shared = ScreeningBudget()
        private let retry = OSAllocatedUnfairLock(initialState: ContinuousClock.now)

        var available: Bool { retry.withLock { $0 <= .now } }

        func wait(milliseconds: Int, isolation: isolated (any Actor)? = #isolation,
                  submit: (@escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
            await withCheckedContinuation { continuation in
                let pending = OSAllocatedUnfairLock(initialState: Optional(continuation))
                let finish: @Sendable (Bool) -> Void = { [retry] success in
                    let waiter = pending.withLock { state in
                        defer { state = nil }
                        return state
                    }
                    guard let waiter else { return }
                    if !success { retry.withLock { $0 = .now + .milliseconds(500) } }
                    waiter.resume(returning: success)
                }
                submit(finish)
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(milliseconds)) {
                    finish(false)
                }
            }
        }
    }

    static func prefersMetal(comparisons: Int, minimum: Double) -> Bool {
        #if DEBUG
        // Unoptimized SIMD and range loops dominate as early as Imperial.
        return comparisons >= 65_536
        #else
        // In an optimized build the 399-body CPU scan beat command overhead.
        // Favor the CPU until there are several times more potential pairs.
        return comparisons >= (minimum == 0 ? 400_000 : 300_000)
        #endif
    }

    static func broadPhase(_ boxes: [Box], moving: Int, minimum: Double,
                           budget: ScreeningBudget? = nil) async throws -> [UInt32]? {
        try Task.checkCancellation()
        let count = boxes.count
        let comparisons = moving * (2 * count - moving - 1) / 2
        guard count <= GeometryService.maximumAssemblyBodyCount, comparisons >= 65_536,
              budget == nil || prefersMetal(comparisons: comparisons, minimum: minimum),
              budget?.available != false, let screening = Screening.shared else { return nil }
        let width = (count + 31) / 32
        let device = screening.queue.device
        guard let input = device.makeBuffer(length: count * 2 * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared),
              let output = device.makeBuffer(length: count * width * MemoryLayout<UInt32>.stride, options: .storageModeShared),
              let command = screening.queue.makeCommandBuffer() else { return nil }
        let bounds = input.contents().bindMemory(to: SIMD4<Float>.self, capacity: 2 * count)
        for (index, box) in boxes.enumerated() {
            // Outward rounding plus a small absolute guard for subnormals.
            // Expand only the upper bound, as both directions are compared.
            let low = box.0 - 1e-6, high = box.1 + minimum + 1e-6
            let a = SIMD4(Float(low.x).nextDown, Float(low.y).nextDown, Float(low.z).nextDown, 0)
            let b = SIMD4(Float(high.x).nextUp, Float(high.y).nextUp, Float(high.z).nextUp, 0)
            guard a.x.isFinite, a.y.isFinite, a.z.isFinite, b.x.isFinite, b.y.isFinite, b.z.isFinite else { return nil }
            bounds[2 * index] = a
            bounds[2 * index + 1] = b
        }
        guard let encoder = command.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(screening.pipeline)
        encoder.setBuffer(input, offset: 0, index: 0)
        encoder.setBuffer(output, offset: 0, index: 1)
        encoder.dispatchThreadgroups(MTLSize(width: width, height: count, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        encoder.endEncoding()
        let success: Bool
        if let budget {
            success = await budget.wait(milliseconds: minimum == 0 ? 1 : 3) { finish in
                command.addCompletedHandler { finish($0.status == .completed) }
                command.commit()
            }
        } else {
            // Isolated benchmarks measure through completion, including queue contention.
            success = await withCheckedContinuation { continuation in
                command.addCompletedHandler { continuation.resume(returning: $0.status == .completed) }
                command.commit()
            }
        }
        try Task.checkCancellation()
        guard success else { return nil }
        return Array(UnsafeBufferPointer(start: output.contents().assumingMemoryBound(to: UInt32.self), count: count * width))
    }

    static func needsProbe(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>,
                                   _ minimum: Double) -> Bool {
        if minimum == 0 { return a.x < d.x && c.x < b.x && a.y < d.y && c.y < b.y && a.z < d.z && c.z < b.z }
        let distance = simd_length(simd_max(.zero, simd_max(a - d, c - b)))
        if distance == 0 { return true }
        if distance >= minimum { return false }
        let magnitude = simd_reduce_max(simd_max(simd_max(simd_abs(a), simd_abs(b)), simd_max(simd_abs(c), simd_abs(d))))
        return BodyClearance.fallsBelow(minimum, distance: distance, magnitude: magnitude)
    }
}
