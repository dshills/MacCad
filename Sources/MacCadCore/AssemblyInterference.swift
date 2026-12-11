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

    /// Sample the two endpoints and three equally spaced interior positions.
    /// The provider resolves native B-reps at each position without committing the pose.
    public static func checkTravel(from start: Double, to end: Double, moving: Set<CADID>, using geometry: GeometryService,
                                   bodiesAt: @Sendable (Double) async throws -> [EvaluatedBody]) async throws -> [Sample] {
        try Task.checkCancellation()
        guard start.isFinite, end.isFinite, start != end else {
            throw GeometryFailure(.invalidInput, "Choose two distinct finite positions to check travel.")
        }

        var samples: [Sample] = []
        let last = travelSampleCount - 1
        for index in 0...last {
            try Task.checkCancellation()
            let fraction = Double(index) / Double(last)
            let value = index == last ? end : (1 - fraction) * start + fraction * end
            let report: Report
            do {
                let bodies = try await bodiesAt(value)
                report = try await check(bodies: bodies, moving: moving, using: geometry)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                report = Report(issues: [.poseUnavailable(error.localizedDescription)])
            }
            samples.append(Sample(value: value, report: report))
        }
        try Task.checkCancellation()
        return samples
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
