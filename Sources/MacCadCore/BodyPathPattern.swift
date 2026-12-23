import Foundation
import MacCadSketch
import simd

/// Translate a source solid from the first layout center to each subsequent
/// center, retaining the source's offset and orientation.
public struct BodyPointPatternParameters: Codable, Equatable, Sendable {
    public static let countRange = 2...CutPattern.maximumInstances
    public let centers: [CADID]
    public let result: BodyCopyResult

    public let samePurchase: Bool

    public init(centers: [CADID], result: BodyCopyResult = .newBody, samePurchase: Bool = false) throws {
        guard Self.countRange.contains(centers.count) else {
            throw ModelInputError("Choose 2 to \(Self.countRange.upperBound) centers including the seed.", fields: .instances)
        }
        guard Set(centers).count == centers.count else {
            throw ModelInputError("Choose each layout center only once.", fields: .profile)
        }
        self.centers = centers; self.result = result; self.samePurchase = samePurchase
    }

    private static let allowedKeys: Set<String> = ["centers", "result", "samePurchase"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(centers: o.get("centers"), result: o.get("result", default: .newBody),
                      samePurchase: o.get("samePurchase", default: false))
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(centers, forKey: "centers")
        try o.encodeIfTrue(samePurchase, forKey: "samePurchase")
        try o.encodeIfNotDefault(result, default: .newBody, forKey: "result")
    }

    public static func supports(_ entity: SketchEntity) -> Bool {
        HoleParameters.sketchCenter(in: entity.curve) != nil
    }

    public static func outputKey(source: CADID, center: CADID) -> String {
        "pattern/\(source)/point/\(center)"
    }

    public func stationPoints(in draft: SketchDraft) throws -> [Point2] {
        let selected = Set(centers)
        let entities = Dictionary(grouping: draft.entities.filter { selected.contains($0.id) }, by: \.id)
        var points = [Point2]()
        for (index, id) in centers.enumerated() {
            guard let matches = entities[id], matches.count == 1,
                  let center = HoleParameters.sketchCenter(in: matches[0].curve) else {
                throw GeometryFailure(.reference, "Replace layout center \(index + 1) with a point, circle or arc.",
                                      fields: .profile, sketchEntity: id, inputIndex: index)
            }
            guard draft.coordinateSpace.contains(center) else {
                throw GeometryFailure(.invalidInput, "Keep each pattern center within the sketch coordinate range.",
                                      fields: .profile, sketchEntity: id, inputIndex: index)
            }
            if let prior = points.firstIndex(where: { simd_distance($0, center) <= SketchSolver.linearTolerance }) {
                throw GeometryFailure(.invalidInput, "Layout centers \(prior + 1) and \(index + 1) coincide. Choose distinct positions.",
                                      fields: .profile, sketchEntity: id, inputIndex: index)
            }
            points.append(center)
        }
        return points
    }

    func copies(of source: EvaluatedBody, in layout: EvaluatedSketch) throws -> [BodyPatternParameters.Placement] {
        let points = try stationPoints(in: layout.solution.sketch)
        return centers.indices.dropFirst().map { index in
            let offset = points[index] - points[0]
            let translation = offset.x * layout.frame.xDirection + offset.y * layout.frame.yDirection
            return .init(provenanceKey: Self.outputKey(source: source.id, center: centers[index]),
                         label: "Center \(index + 1)", motion: .rigid(.init(translation: translation)))
        }
    }
}

public struct BodyPathPatternParameters: Codable, Equatable, Sendable {
    public let entity: CADID
    public let count: Int
    public let reverse: Bool
    public let keepOrientation: Bool
    public let result: BodyCopyResult
    /// One-based positions persist even while a smaller count makes them dormant.
    public let omittedInstances: Set<Int>
    /// Ordered, persistent identities of the curves following the selected edge.
    public let continuation: [CADID]
    /// First interval along the path in millimeters. When omitted, distribute over the whole path.
    public let pitch: Double?
    /// Last interval in millimeters. Intervening intervals change linearly from the first.
    public let endPitch: Double?

    /// Travel to the last position, including skipped positions, when the pitch is explicit.
    public var travel: Double? { pitch.map { distance(to: count - 1, firstPitch: $0) } }

    public init(entity: CADID, count: Int, reverse: Bool = false, keepOrientation: Bool = false,
                result: BodyCopyResult = .newBody, omittedInstances: Set<Int> = [], continuation: [CADID] = [],
                pitch: Double? = nil, endPitch: Double? = nil) throws {
        guard continuation.count < SweepParameters.pathCountRange.upperBound,
              Set(continuation).count == continuation.count, !continuation.contains(entity) else {
            throw ModelInputError("Use up to 16 distinct path curves.", fields: .path)
        }
        let copyPositions = 2...CutPattern.maximumInstances
        guard copyPositions.contains(count) else {
            throw ModelInputError("A path pattern needs 2 to \(CutPattern.maximumInstances) positions.", fields: .instances)
        }
        if let pitch, !pitch.isFinite || pitch < SketchParameters.pathDistanceRange.lowerBound {
            throw ModelInputError("Enter a path pitch of at least 0.001 mm.", fields: .pathDistance)
        }
        if let endPitch {
            guard pitch != nil else {
                throw ModelInputError("Enter a starting pitch before setting an end pitch.", fields: .pathDistance, .pathEndPitch)
            }
            guard count >= 3 else {
                throw ModelInputError("A variable pitch needs at least three positions.", fields: .instances, .pathEndPitch)
            }
            guard endPitch.isFinite, endPitch >= SketchParameters.pathDistanceRange.lowerBound else {
                throw ModelInputError("Enter an end pitch of at least 0.001 mm.", fields: .pathEndPitch)
            }
        }
        guard omittedInstances.allSatisfy(copyPositions.contains) else {
            throw ModelInputError("Omit only copy positions. The source must stay active.", fields: .instances)
        }
        guard (2...count).contains(where: { !omittedInstances.contains($0) }) else {
            throw ModelInputError("Keep at least one copy in the path pattern.", fields: .instances)
        }
        self.entity = entity; self.count = count; self.reverse = reverse; self.keepOrientation = keepOrientation
        self.result = result; self.omittedInstances = omittedInstances; self.continuation = continuation
        self.pitch = pitch; self.endPitch = endPitch
        if let travel, !travel.isFinite {
            throw ModelInputError("Reduce the pitch or count to keep the total distance finite.", fields: travelFields)
        }
    }

    private static let allowedKeys: Set<String> = [
        "entity", "count", "reverse", "keepOrientation", "result", "omittedInstances", "continuation", "pitch", "endPitch"
    ]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        let omissions: [Int] = try o.get("omittedInstances", default: [])
        let positions = Set(omissions)
        guard positions.count == omissions.count else { throw SketchError.invalid("Duplicate path pattern omission.") }
        try self.init(entity: o.get("entity"), count: o.get("count"), reverse: o.get("reverse", default: false),
                      keepOrientation: o.get("keepOrientation", default: false), result: o.get("result", default: .newBody),
                      omittedInstances: positions, continuation: o.get("continuation", default: []),
                      pitch: o.getPresent("pitch"), endPitch: o.getPresent("endPitch"))
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(entity, forKey: "entity"); try o.encode(count, forKey: "count")
        try o.encodeIfTrue(reverse, forKey: "reverse"); try o.encodeIfTrue(keepOrientation, forKey: "keepOrientation")
        try o.encodeIfNotDefault(result, default: .newBody, forKey: "result")
        try o.encodeIfNonEmpty(omittedInstances.sorted(), forKey: "omittedInstances")
        try o.encodeIfNonEmpty(continuation, forKey: "continuation")
        try o.encodeIfPresent(pitch, forKey: "pitch"); try o.encodeIfPresent(endPitch, forKey: "endPitch")
    }

    public static func supports(_ entity: SketchEntity) -> Bool { entity.contributesToProfile }

    /// Discover only on explicit selection. Rebuilds use the saved curves, even if new neighbors appear.
    public static func connectedContinuation(in draft: SketchDraft, startingAt entity: CADID) throws -> [CADID] {
        guard let first = draft.entities.first(where: { $0.id == entity && supports($0) }),
              let route = connectedRoute(in: draft, first: first) else {
            throw ModelInputError("Choose an end curve of an unbranched path or a curve on a closed loop of 2 to 16 curves.",
                                  fields: .path)
        }
        return Array(route.ids.dropFirst())
    }

    private static func connectedRoute(in draft: SketchDraft, first: SketchEntity, matching saved: [CADID]? = nil)
        -> (ids: [CADID], start: Point2)? {
        // On a loop both directions work. Prefer the selected edge's authored direction.
        for endpoint in [SketchRef.Role.start, .end] {
            guard let start = first.curve.point(endpoint),
                  let ids = try? SweepParameters.connectedPath(in: draft, startingAt: first.id, near: start),
                  ids.count >= 2, saved == nil || saved == ids else { continue }
            return (ids, start)
        }
        return nil
    }

    private struct Span {
        let edge: SketchEntity
        let fromEnd: Bool
    }

    private struct Route {
        let spans: [Span]
        let seam: Point2?
        var closed: Bool { seam != nil || spans[0].edge.curve.kind == .circle }

        func lengths() throws -> [Double] {
            try spans.map { span in
                do { return try SketchFrame.pathLength(span.edge.curve) }
                catch let failure as GeometryFailure {
                    throw GeometryFailure(failure.kind, failure.message, fields: .path, sketchEntity: span.edge.id)
                }
            }
        }
    }

    private func resolve(in draft: SketchDraft) throws -> Route {
        let ids = [entity] + continuation
        let selected = Set(ids)
        let byID = Dictionary(grouping: draft.entities.filter { selected.contains($0.id) }, by: \.id)
        let edges = try ids.map { id in
            guard let matches = byID[id], matches.count == 1, let edge = matches.first, Self.supports(edge) else {
                throw GeometryFailure(.reference, "A path curve is unavailable. Select a replacement path.",
                                      fields: .path, sketchEntity: id)
            }
            return edge
        }
        if continuation.isEmpty {
            return Route(spans: [Span(edge: edges[0], fromEnd: reverse)], seam: nil)
        }
        let disconnected = GeometryFailure(.reference, "The saved curves no longer form one connected path in order.",
                                           fields: .path, sketchEntity: entity)
        let subset = SketchDraft(entities: edges)
        guard let path = Self.connectedRoute(in: subset, first: edges[0], matching: ids) else { throw disconnected }
        var entry = path.start
        var spans: [Span] = []
        for edge in edges {
            guard let start = edge.curve.point(.start), let end = edge.curve.point(.end) else { throw disconnected }
            let fromEnd = simd_distance(entry, start) > SketchSolver.linearTolerance
            spans.append(Span(edge: edge, fromEnd: fromEnd != reverse))
            entry = fromEnd ? start : end
        }
        if reverse { spans.reverse() }
        let closed = simd_distance(entry, path.start) <= SketchSolver.linearTolerance
        return Route(spans: spans, seam: closed ? path.start : nil)
    }

    public func pathLength(in draft: SketchDraft) throws -> Double { try resolve(in: draft).lengths().reduce(0, +) }
    public func isClosed(in draft: SketchDraft) throws -> Bool { try resolve(in: draft).closed }

    /// First interval after validating the full pattern against the available path.
    public func spacing(in draft: SketchDraft) throws -> Double {
        let route = try resolve(in: draft)
        return try spacing(for: route, length: route.lengths().reduce(0, +))
    }

    private var travelFields: [ModelInputError.Field] {
        endPitch == nil ? [.pathDistance, .instances] : [.pathDistance, .pathEndPitch, .instances]
    }

    private func distance(to position: Int, firstPitch: Double) -> Double {
        guard let endPitch, position > 1 else { return firstPitch * Double(position) }
        // Sum the first i intervals directly. Their mean is the pitch halfway
        // between interval 0 and interval i-1, with the last interval at count-2.
        let fraction = Double(position - 1) / Double(2 * (count - 2))
        return Double(position) * (firstPitch + (endPitch - firstPitch) * fraction)
    }

    private func spacing(for route: Route, length: Double) throws -> Double {
        let minimum = SketchParameters.pathDistanceRange.lowerBound
        if let pitch, let travel {
            // Skipped positions retain their traveled distance, even at the end of the pattern.
            let limit = route.closed ? length - minimum : length
            let hasSpline = route.spans.contains { $0.edge.curve.kind == .spline }
            let roundoff = 16 * length.ulp + (hasSpline ? max(1e-9, length * 1e-13) : 0)
            guard travel <= limit + roundoff else {
                let message = route.closed
                    ? "Reduce the pitch or count to leave at least 0.001 mm before the path repeats."
                    : "Reduce the pitch or count to keep the last position on the path."
                throw ModelInputError(message, fields: travelFields)
            }
            return pitch
        }
        let spacing = length / Double(route.closed ? count : count - 1)
        // Existing complete circles use angular divisions, including small radii.
        guard route.spans[0].edge.curve.kind == .circle || spacing >= minimum else {
            throw ModelInputError("Reduce the count or lengthen the path to space positions at least 0.001 mm apart.",
                                  fields: .instances, .path)
        }
        return spacing
    }

    public func stationPoints(on entity: SketchEntity) throws -> [Point2] {
        try stationPoints(in: SketchDraft(entities: [entity]))
    }

    /// Sketch-local positions for the source, active copies and omitted copies, in travel order.
    public func stationPoints(in draft: SketchDraft) throws -> [Point2] {
        try stations(in: draft, frame: SketchFrame(.xy)).map { Point2($0.origin.x, $0.origin.y) }
    }

    private typealias Station = (origin: SIMD3<Double>, tangent: SIMD3<Double>)

    private func stations(in draft: SketchDraft, frame: SketchFrame) throws -> [Station] {
        let route = try resolve(in: draft)
        let lengths = try route.lengths()
        let total = lengths.reduce(0, +)
        let step = try spacing(for: route, length: total)
        var index = 0
        do {
            let curve = route.spans[0].edge.curve
            if case .circle = curve {
                // A closed route starts on +X in both directions and never repeats the seam.
                let sign = reverse ? -1.0 : 1.0
                return try (0..<count).map { position in
                    let turns = pitch == nil ? Double(position) / Double(count) : distance(to: position, firstPitch: step) / total
                    let angle = sign * turns * (2 * .pi)
                    let station = try SketchFrame.perpendicularToPath(curve, at: .customAngle, in: frame, circleAngle: angle)
                    return (station.origin, sign * station.normal)
                }
            }
            // Resolve numerical ties at a joint to the outgoing span. The sketch joining
            // tolerance is too large here and would snap nearby stations to the corner.
            let roundoff = max(1e-9, 16 * total.ulp)
            var prefix = 0.0
            return try (0..<count).map { position in
                let distance = self.distance(to: position, firstPitch: step)
                while index + 1 < lengths.count, distance + roundoff >= prefix + lengths[index] {
                    prefix += lengths[index]
                    index += 1
                }
                let span = route.spans[index]
                let local = distance - prefix
                let atEnd = !route.closed && distance + roundoff >= total
                if local <= roundoff || atEnd {
                    let endpoint: SketchPathEndpoint = atEnd != span.fromEnd ? .end : .start
                    let station = try SketchFrame.perpendicularToPath(span.edge.curve, at: endpoint, in: frame)
                    // Preserve the original seam even when the closing endpoints differ by sketch tolerance.
                    if position == 0, let seam = route.seam { return (frame.world(seam), station.normal) }
                    // At the open route's end the incoming tangent points out of the curve.
                    return (station.origin, atEnd ? -station.normal : station.normal)
                }
                let station = try SketchFrame.pathStation(span.edge.curve, fromEnd: span.fromEnd, distance: local,
                                                          length: lengths[index], in: frame)
                return (station.origin, station.normal)
            }
        } catch let failure as GeometryFailure {
            throw GeometryFailure(failure.kind, failure.message, fields: .path, .instances, sketchEntity: route.spans[index].edge.id)
        }
    }

    func copies(of source: EvaluatedBody, along path: EvaluatedSketch) throws -> [BodyPatternParameters.Placement] {
        let positions = try stations(in: path.solution.sketch, frame: path.frame)
        let start = positions[0]
        let axis = simd_normalize(path.frame.normal)
        return (1..<count).compactMap { position in
            guard !omittedInstances.contains(position + 1) else { return nil }
            let station = positions[position]
            let angle = keepOrientation ? 0 : atan2(simd_dot(axis, simd_cross(start.tangent, station.tangent)),
                                                   simd_dot(start.tangent, station.tangent))
            let rotation = simd_quatd(angle: angle, axis: axis)
            // Move the path's start station to this station, preserving any initial offset of the solid.
            let translation = station.origin - rotation.act(start.origin)
            return .init(provenanceKey: "pattern/\(source.id)/path/\(position)", label: "Position \(position + 1)",
                         motion: .oriented(rotation: rotation, translation: translation))
        }
    }
}
