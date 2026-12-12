import Foundation
import MacCadSketch

public enum AssemblyInterference {
    public struct Overlap: Equatable, Sendable {
        public let firstBodyID: CADID
        public let secondBodyID: CADID
        /// Shared solid volume in cubic millimeters.
        public let volume: Double
    }

    public enum Issue: Equatable, Sendable {
        case unavailableBody(CADID)
        case pairUnverified(first: CADID, second: CADID, reason: String)
        case probeLimit
        case poseUnavailable(String)
    }

    public struct Report: Equatable, Sendable {
        public let overlaps: [Overlap]
        public let issues: [Issue]

        public init(overlaps: [Overlap] = [], issues: [Issue] = []) {
            self.overlaps = overlaps
            self.issues = issues
        }

        public var isComplete: Bool { issues.isEmpty }
        public var collidingBodyIDs: Set<CADID> {
            Set(overlaps.flatMap { [$0.firstBodyID, $0.secondBodyID] })
        }
    }

    public struct Sample: Equatable, Sendable {
        public let value: Double
        public let report: Report
    }

    public static let maximumPairProbes = 256
    public static let travelSampleCount = 5
    private static let windowBudget = 24

    /// Supply all native bodies at the pose, including hidden bodies. Check each pair with at least one moving body.
    /// Pass all active body IDs to check the entire assembly at its current pose.
    public static func check(bodies: [EvaluatedBody], moving: Set<CADID>, using geometry: GeometryService) async throws -> Report {
        try Task.checkCancellation()
        guard !moving.isEmpty else { return Report() }

        let bodyIDs = Set(bodies.map(\.id))
        var unavailable = moving.subtracting(bodyIDs)
        let eligible = bodies.filter { body in
            guard hasUsableBounds(body.scene.properties) else {
                unavailable.insert(body.id)
                return false
            }
            return true
        }
        var issues = unavailable.sorted().map(Issue.unavailableBody)
        var overlaps: [Overlap] = []
        var probes = 0

        for (index, movingBody) in eligible.enumerated() where moving.contains(movingBody.id) {
            for (otherIndex, otherBody) in eligible.enumerated() where otherBody.id != movingBody.id {
                try Task.checkCancellation()
                if otherIndex < index && moving.contains(otherBody.id) { continue }
                guard boundsMayOverlap(movingBody.scene.properties, otherBody.scene.properties) else { continue }
                guard probes < maximumPairProbes else {
                    issues.append(.probeLimit)
                    return Report(overlaps: overlaps, issues: issues)
                }
                probes += 1
                let (first, second) = index < otherIndex ? (movingBody, otherBody) : (otherBody, movingBody)
                do {
                    let volume = try await geometry.overlapVolume(between: first.scene.solid, and: second.scene.solid)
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
        }
        try Task.checkCancellation()
        return Report(overlaps: overlaps, issues: issues)
    }

    public enum TravelSampling: Sendable {
        case quick
        /// Pure translation of the entire moving set. All other bodies remain stationary.
        case linear
        /// Angles in radians. A screw drive can also translate its nut.
        case angular
    }

    /// Return exact solid checks in travel order, including the five quick-check stations.
    /// Adaptive modes refine the first observed overlap, never certify unsampled poses.
    public static func checkTravel(from start: Double, to end: Double, moving: Set<CADID>,
                                   sampling: TravelSampling = .quick, using geometry: GeometryService,
                                   bodiesAt: @Sendable (Double) async throws -> [EvaluatedBody]) async throws -> [Sample] {
        try Task.checkCancellation()
        guard start.isFinite, end.isFinite, start != end else {
            throw GeometryFailure(.invalidInput, "Choose two distinct finite positions to check travel.")
        }

        var initial: [CADID: SolidProperties] = [:], final: [CADID: SolidProperties] = [:]
        func probe(_ value: Double) async throws -> Sample {
            try Task.checkCancellation()
            let report: Report
            do {
                let bodies = try await bodiesAt(value)
                report = try await check(bodies: bodies, moving: moving, using: geometry)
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
                for obstacle in fixed.values {
                    try Task.checkCancellation()
                    guard let window = translationWindow(from: a, to: b, against: obstacle),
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

        var visited = Set(samples.map(\.value))
        for fraction in fractions {
            let value = position(fraction)
            guard visited.insert(value).inserted else { continue }
            samples.append(try await probe(value))
            if samples.count == travelSampleCount + windowBudget { break }
        }
        func precedes(_ lhs: Sample, _ rhs: Sample) -> Bool { start < end ? lhs.value < rhs.value : lhs.value > rhs.value }
        samples.sort(by: precedes)
        if let first = samples.firstIndex(where: { !$0.report.overlaps.isEmpty }), first > 0,
           samples[first - 1].report.isComplete {
            var clear = samples[first - 1].value, overlapping = samples[first].value
            let tolerance = sampling == .linear ? 0.001 : Double.pi / 3600
            let refinementLimit = sampling == .linear ? 20 : 8
            for _ in 0..<refinementLimit {
                guard abs(overlapping - clear) > tolerance else { break }
                let midpoint = 0.5 * clear + 0.5 * overlapping
                guard midpoint != clear, midpoint != overlapping else { break }
                let sample = try await probe(midpoint)
                samples.append(sample)
                if !sample.report.overlaps.isEmpty { overlapping = midpoint }
                else if sample.report.isComplete { clear = midpoint }
                else { break }
            }
            samples.sort(by: precedes)
        }
        try Task.checkCancellation()
        return samples
    }

    /// Each side of a translating box is affine in the travel fraction. Intersect
    /// its six strict overlap inequalities to narrow even a very brief encounter.
    private static func translationWindow(from a: SolidProperties, to b: SolidProperties,
                                          against fixed: SolidProperties) -> ClosedRange<Double>? {
        var lower = 0.0, upper = 1.0
        func requirePositive(_ start: Double, _ end: Double) -> Bool {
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

    private static func hasUsableBounds(_ properties: SolidProperties) -> Bool {
        properties.solidCount == 1 && properties.volume.isFinite && properties.volume > 0 && (0..<3).allSatisfy { axis in
            properties.minimum[axis].isFinite && properties.maximum[axis].isFinite
                && properties.minimum[axis] < properties.maximum[axis]
        }
    }

    private static func boundsMayOverlap(_ first: SolidProperties, _ second: SolidProperties) -> Bool {
        (0..<3).allSatisfy { axis in
            first.minimum[axis] < second.maximum[axis] && second.minimum[axis] < first.maximum[axis]
        }
    }
}
