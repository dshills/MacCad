import Foundation
import MacCadSketch
import simd

public enum DatumPlane: String, CaseIterable, Codable, Sendable { case xy = "XY", xz = "XZ", yz = "YZ" }

public enum SketchPathEndpoint: String, CaseIterable, Codable, Sendable {
    case start, end, quarterTurn, halfTurn, threeQuarterTurn, customAngle, distanceFromStart, distanceFromEnd

    public var usesPathDistance: Bool { self == .distanceFromStart || self == .distanceFromEnd }

    public static func supportedPositions(for curve: Curve) -> [Self] {
        guard curve.isProfileEdge else { return [] }
        if case .circle = curve { return [.start, .quarterTurn, .halfTurn, .threeQuarterTurn, .customAngle] }
        return [.start, .end, .distanceFromStart, .distanceFromEnd]
    }

    fileprivate var circleRadial: Point2? {
        switch self {
        case .start: Point2(1, 0); case .quarterTurn: Point2(0, 1)
        case .halfTurn: Point2(-1, 0); case .threeQuarterTurn: Point2(0, -1)
        case .end, .customAngle, .distanceFromStart, .distanceFromEnd: nil
        }
    }
}

public struct SketchFrame: Codable, Equatable, Sendable {
    public let origin, xDirection, yDirection: SIMD3<Double>
    public var normal: SIMD3<Double> { simd_cross(xDirection, yDirection) }

    public init(origin: SIMD3<Double>, xDirection: SIMD3<Double>, yDirection: SIMD3<Double>) {
        self.origin = origin; self.xDirection = xDirection; self.yDirection = yDirection
    }

    public init(_ plane: DatumPlane) {
        self.init(origin: .zero, xDirection: plane == .yz ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0),
                  yDirection: plane == .xy ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1))
    }

    private static let allowedKeys: Set<String> = ["origin", "xDirection", "yDirection"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: Self.allowedKeys)
        self.init(origin: try object.get("origin"), xDirection: try object.get("xDirection"), yDirection: try object.get("yDirection"))
        guard isValid else { throw SketchError.invalid("Invalid sketch frame.") }
    }

    fileprivate var isValid: Bool {
        abs(simd_length(xDirection) - 1) < 1e-8 && abs(simd_length(yDirection) - 1) < 1e-8
            && abs(simd_dot(xDirection, yDirection)) < 1e-8 && Self.validOrigin(origin)
    }

    public static func planar(origin: SIMD3<Double>, normal: SIMD3<Double>,
                              preserving previous: SketchFrame?, preserveNormal: Bool = true) throws -> SketchFrame {
        let length = simd_length(normal)
        guard length.isFinite, length > 0, [origin.x, origin.y, origin.z].allSatisfy(\.isFinite) else {
            throw GeometryFailure(.reference, "The support does not define a usable plane.")
        }
        let unit = normal / length
        let direction = preserveNormal && (previous.map { simd_dot($0.normal, unit) < 0 } ?? false) ? -unit : unit
        return try projected(anchor: previous?.origin ?? .zero, ontoOrigin: origin, normal: direction,
                             preferredX: previous?.xDirection ?? SIMD3(1, 0, 0),
                             fallbackX: previous == nil ? SIMD3(0, 1, 0) : nil)
    }

    static func projected(anchor: SIMD3<Double>, ontoOrigin origin: SIMD3<Double>, normal: SIMD3<Double>,
                          preferredX: SIMD3<Double>, fallbackX: SIMD3<Double>? = nil) throws -> SketchFrame {
        let projectedOrigin = anchor - simd_dot(anchor - origin, normal) * normal
        guard validOrigin(projectedOrigin) else {
            throw GeometryFailure(.reference, "The projected sketch frame is outside the supported coordinate range.")
        }
        func project(_ vector: SIMD3<Double>) -> SIMD3<Double> { vector - simd_dot(vector, normal) * normal }
        let candidate = project(preferredX)
        let x: SIMD3<Double>
        if simd_length(candidate) >= 1e-6 {
            x = simd_normalize(candidate)
        } else if let fallback = fallbackX.map(project), simd_length(fallback) >= 1e-6 {
            x = simd_normalize(fallback)
        } else {
            throw GeometryFailure(.reference, "The sketch frame no longer fits the support face.")
        }
        return SketchFrame(origin: projectedOrigin, xDirection: x, yDirection: simd_cross(normal, x))
    }

    /// The second point sets positive local X and the third lies on the positive local Y side.
    public static func throughVertices(origin: SIMD3<Double>, xDirection: SIMD3<Double>,
                                       planeSide: SIMD3<Double>) throws -> SketchFrame {
        guard validOrigin(origin) else {
            throw GeometryFailure(.reference, "The origin vertex is outside the supported sketch frame range.",
                                  fields: .vertices, inputIndex: 0)
        }
        let tolerance = SketchSolver.linearTolerance
        let baseline = xDirection - origin, baselineLength = simd_length(baseline)
        guard baselineLength.isFinite, baselineLength > tolerance else {
            throw GeometryFailure(.reference, "Choose an X direction vertex distinct from the origin.",
                                  fields: .vertices, inputIndex: 1)
        }
        let x = baseline / baselineLength
        let normal = simd_cross(x, planeSide - origin), perpendicularDistance = simd_length(normal)
        guard perpendicularDistance.isFinite, perpendicularDistance > tolerance else {
            throw GeometryFailure(.reference, "Choose a plane side vertex away from the line through the first two vertices.",
                                  fields: .vertices, inputIndex: 2)
        }
        return SketchFrame(origin: origin, xDirection: x, yDirection: simd_cross(normal / perpendicularDistance, x))
    }

    /// Use the path normal as local X and face the direction of travel at the selected station.
    public static func perpendicularToPath(_ curve: Curve, at endpoint: SketchPathEndpoint,
                                           in path: SketchFrame, circleAngle: Double? = nil,
                                           pathDistance: Double? = nil) throws -> SketchFrame {
        if endpoint.usesPathDistance {
            guard let pathDistance, circleAngle == nil else {
                throw GeometryFailure(.reference, "Enter a distance along the open path segment.", fields: .pathDistance)
            }
            let segment = try pathSegment(curve, at: endpoint, distance: pathDistance)
            do {
                return try pathEndpointFrame(segment, at: endpoint == .distanceFromStart ? .start : .end, in: path)
            } catch let failure as GeometryFailure {
                throw GeometryFailure(.reference, failure.message, fields: .pathDistance)
            }
        }
        guard pathDistance == nil, endpoint == .customAngle || circleAngle == nil,
              curve.isValid(in: .planarFace) else {
            throw GeometryFailure(.reference, "Choose a usable position on the path.", fields: .support)
        }
        return try pathEndpointFrame(curve, at: endpoint, in: path, circleAngle: circleAngle)
    }

    private static func pathEndpointFrame(_ curve: Curve, at endpoint: SketchPathEndpoint,
                                          in path: SketchFrame, circleAngle: Double? = nil) throws -> SketchFrame {
        let invalid = GeometryFailure(.reference, "Choose a usable position on the path.", fields: .support)
        let point: Point2, tangent: Point2
        if case .circle(let center, let radius) = curve {
            let radial: Point2
            if endpoint == .customAngle {
                guard let circleAngle else { throw invalid }
                try SketchParameters.validatePathAngle(circleAngle)
                // Keep custom cardinal angles coincident with the exact presets.
                let angle = circleAngle.remainder(dividingBy: 2 * .pi)
                radial = switch angle {
                case 0: Point2(1, 0); case .pi / 2: Point2(0, 1)
                case .pi, -.pi: Point2(-1, 0); case -.pi / 2: Point2(0, -1)
                default: Point2(cos(angle), sin(angle))
                }
            } else {
                guard let preset = endpoint.circleRadial else { throw invalid }
                radial = preset
            }
            point = center + radius * radial
            tangent = Point2(-radial.y, radial.x)
        } else {
            if endpoint == .customAngle {
                throw GeometryFailure(.reference, "Choose a complete circle for the custom path angle.", fields: .support)
            }
            guard endpoint == .start || endpoint == .end,
                  let limit = curve.point(endpoint == .start ? .start : .end) else { throw invalid }
            point = limit
            let travel = endpoint == .start ? 1.0 : -1.0
            switch curve {
            case .line(let start, let end): tangent = travel * (end - start)
            case .arc(_, _, let start, let sweep):
                let angle = endpoint == .start ? start : start + sweep
                tangent = travel * (sweep > 0 ? 1 : -1) * Point2(-sin(angle), cos(angle))
            case .spline(let start, let first, let second, let end):
                // The first distinct pole gives the limiting direction at a stationary endpoint.
                let poles = endpoint == .start ? [first, second, end] : [second, first, start]
                guard let next = poles.first(where: { $0 != point }) else { throw invalid }
                let direction = next - point
                tangent = direction / max(abs(direction.x), abs(direction.y))
            case .circle, .point: throw invalid
            }
        }
        let origin = path.world(point), pathNormal = path.normal
        let direction = tangent.x * path.xDirection + tangent.y * path.yDirection
        let pathNormalLength = simd_length(pathNormal), directionLength = simd_length(direction)
        guard validOrigin(origin), pathNormalLength.isFinite, pathNormalLength > 0,
              directionLength.isFinite, directionLength > 0 else { throw invalid }
        let x = pathNormal / pathNormalLength
        return SketchFrame(origin: origin, xDirection: x, yDirection: simd_cross(direction / directionLength, x))
    }

    public static func pathLength(_ curve: Curve) throws -> Double {
        guard curve.isValid(in: .planarFace) else {
            throw GeometryFailure(.reference, "Choose a usable path segment.", fields: .pathDistance)
        }
        switch curve {
        case .line(let start, let end): return simd_distance(start, end)
        case .arc(_, let radius, _, let sweep): return radius * abs(sweep)
        case .circle(_, let radius): return 2 * .pi * radius
        case .spline(let start, let first, let second, let end):
            return try CubicPathStation(start: start, first: first, second: second, end: end).length(to: 1)
        case .point:
            throw GeometryFailure(.reference, "Choose a usable path segment.", fields: .pathDistance)
        }
    }

    /// Keep the remaining span toward the opposite endpoint, with the curve's authored traversal intact.
    public static func pathSegment(_ curve: Curve, at position: SketchPathEndpoint, distance: Double) throws -> Curve {
        guard position.usesPathDistance, curve.kind != .circle else {
            throw GeometryFailure(.reference, "Choose an open line, arc, or spline for a distance station.", fields: .pathDistance)
        }
        try SketchParameters.validatePathDistance(distance)
        let length = try pathLength(curve)
        let remaining = length - distance
        let minimum = SketchParameters.pathDistanceRange.lowerBound
        let integrationTolerance = curve.kind == .spline ? CubicPathStation.lengthTolerance(length) : 0
        let lengthRoundoff = 4 * max(length.ulp, distance.ulp) + integrationTolerance
        guard remaining + lengthRoundoff >= minimum else {
            throw GeometryFailure(.reference, "Leave at least 0.001 mm between the station and the opposite endpoint.",
                                  fields: .pathDistance)
        }
        let result = try remainingPath(curve, fromStart: position == .distanceFromStart, distance: distance,
                                       length: length, retainedLength: max(remaining, minimum))
        // A generated spline has passed the arc-length check even if its chord is shorter.
        guard result.kind == .spline || result.isValid(in: .planarFace) else {
            throw GeometryFailure(.reference, "The remaining path segment collapses at this distance.", fields: .pathDistance)
        }
        return result
    }

    /// A station on a connected route may lie arbitrarily close to an internal
    /// join. Measure from the nearer end to avoid creating a tiny remainder.
    static func pathStation(_ curve: Curve, fromEnd: Bool, distance: Double, length: Double,
                            in frame: SketchFrame) throws -> SketchFrame {
        guard distance > 0, distance < length, length.isFinite else {
            throw GeometryFailure(.reference, "Choose an interior point on the path.", fields: .path)
        }
        let flip = distance > length / 2
        let fromStart = flip == fromEnd
        let segment = try remainingPath(curve, fromStart: fromStart, distance: flip ? length - distance : distance,
                                        length: length, retainedLength: flip ? distance : length - distance)
        let station = try pathEndpointFrame(segment, at: fromStart ? .start : .end, in: frame)
        guard flip else { return station }
        return SketchFrame(origin: station.origin, xDirection: station.xDirection, yDirection: -station.yDirection)
    }

    private static func remainingPath(_ curve: Curve, fromStart: Bool, distance: Double,
                                      length: Double, retainedLength: Double) throws -> Curve {
        let traveled = fromStart ? distance : retainedLength
        let result: Curve
        switch curve {
        case .line(let start, let end):
            // Interpolate from the nearer endpoint. Retain the minimum span
            // when subtracting an accepted distance rounded it just below the limit.
            let direction = (end - start) / length
            let station: Point2
            if distance <= length - distance {
                station = fromStart ? start + direction * distance : end - direction * distance
            } else {
                station = fromStart ? end - direction * retainedLength : start + direction * retainedLength
            }
            result = fromStart ? .line(station, end) : .line(start, station)
        case .arc(let center, let radius, let start, let sweep):
            let retainedSweep = (sweep > 0 ? 1.0 : -1.0) * (retainedLength / radius)
            let retainedStart = fromStart ? Curve.positiveAngle(start + (sweep - retainedSweep)) : start
            result = .arc(center: center, radius: radius, startAngle: retainedStart, sweep: retainedSweep)
        case .spline(let start, let first, let second, let end):
            let cubic = CubicPathStation(start: start, first: first, second: second, end: end)
            // Invert arc length from the closer endpoint so a short retained span is measured directly.
            let reverse = traveled > length / 2
            let measured = reverse ? (fromStart ? retainedLength : distance) : traveled
            let source = reverse ? cubic.reversed : cubic
            let parameter = try source.parameter(at: measured, totalLength: length)
            let segment = source.segment(at: parameter, keepingEnd: fromStart != reverse)
            guard segment.start != segment.end else {
                throw GeometryFailure(.reference, "The remaining path segment collapses at this distance.", fields: .pathDistance)
            }
            return (reverse ? segment.reversed : segment).curve
        case .circle, .point:
            throw GeometryFailure(.reference, "Choose an open line, arc, or spline for a distance station.", fields: .pathDistance)
        }
        return result
    }

    public func world(_ p: Point2) -> SIMD3<Double> { origin + p.x * xDirection + p.y * yDirection }

    public func offsetAlongNormal(by distance: Double) -> SketchFrame {
        distance == 0 ? self : SketchFrame(origin: origin + distance * normal, xDirection: xDirection, yDirection: yDirection)
    }

    public func placed(atSketchOffset distance: Double) throws -> SketchFrame {
        try SketchParameters.validatePlaneOffset(distance)
        let placed = offsetAlongNormal(by: distance)
        guard Self.validOrigin(placed.origin) else {
            throw ModelInputError("The offset sketch frame is outside the supported coordinate range.", fields: .planeOffset)
        }
        return placed
    }

    /// An explicitly chosen replacement may be perpendicular to the saved X axis.
    /// Keep its projected origin and use the new face's canonical axes in that case.
    public func reattached(to replacement: SketchFrame) throws -> SketchFrame {
        let normal = simd_dot(self.normal, replacement.normal) < 0 ? -replacement.normal : replacement.normal
        return try Self.projected(anchor: origin, ontoOrigin: replacement.origin, normal: normal,
                                  preferredX: xDirection, fallbackX: replacement.xDirection)
    }

    fileprivate static func validOrigin(_ value: SIMD3<Double>) -> Bool {
        [value.x, value.y, value.z].allSatisfy { abs($0) <= SketchCoordinateSpace.faceFrameOriginLimit }
    }
}

private struct CubicPathStation {
    let start, first, second, end: Point2
    var reversed: Self { Self(start: end, first: second, second: first, end: start) }
    var curve: Curve { .spline(start: start, control1: first, control2: second, end: end) }
    private var firstVelocity: Point2 { 3 * (first - start) }
    private var middleVelocity: Point2 { 3 * (second - first) }
    private var lastVelocity: Point2 { 3 * (end - second) }

    private func speed(at t: Double) -> Double {
        let r = 1 - t
        return simd_length((r * r) * firstVelocity + (2 * r * t) * middleVelocity + (t * t) * lastVelocity)
    }

    static func lengthTolerance(_ length: Double) -> Double { max(1e-9, abs(length) * 1e-13) }

    func length(to parameter: Double) throws -> Double {
        func integrate(_ a: Double, _ b: Double, _ fa: Double, _ fm: Double, _ fb: Double,
                       _ estimate: Double, _ tolerance: Double, _ depth: Int) throws -> Double {
            let middle = (a + b) / 2
            let leftSpeed = speed(at: (a + middle) / 2), rightSpeed = speed(at: (middle + b) / 2)
            let left = (middle - a) * (fa + 4 * leftSpeed + fm) / 6
            let right = (b - middle) * (fm + 4 * rightSpeed + fb) / 6
            let error = left + right - estimate
            if abs(error) <= 15 * tolerance { return left + right + error / 15 }
            guard depth > 0 else {
                throw GeometryFailure(.reference, "The spline length could not be measured precisely.", fields: .pathDistance)
            }
            try Task.checkCancellation()
            return try integrate(a, middle, fa, leftSpeed, fm, left, tolerance / 2, depth - 1)
                + integrate(middle, b, fm, rightSpeed, fb, right, tolerance / 2, depth - 1)
        }
        let a = speed(at: 0), m = speed(at: parameter / 2), b = speed(at: parameter)
        let estimate = parameter * (a + 4 * m + b) / 6
        // A non-dyadic stationary point can need deeper subdivision near the speed cusp.
        return try integrate(0, parameter, a, m, b, estimate, Self.lengthTolerance(estimate), 48)
    }

    func parameter(at distance: Double, totalLength: Double) throws -> Double {
        let tolerance = Self.lengthTolerance(distance)
        var low = 0.0, high = 1.0, parameter = distance / totalLength
        for _ in 0..<52 {
            try Task.checkCancellation()
            let error = try length(to: parameter) - distance
            if abs(error) <= tolerance { break }
            if error < 0 { low = parameter } else { high = parameter }
            parameter = (low + high) / 2
        }
        // At a cusp the arc-length inversion can round to either side of the stationary point.
        let acceleration = 2 * max(simd_distance(firstVelocity, middleVelocity), simd_distance(middleVelocity, lastVelocity))
        let resolvableSpeed = max(SketchSolver.linearTolerance, sqrt(8 * tolerance * acceleration))
        guard speed(at: parameter) > resolvableSpeed else {
            throw GeometryFailure(.reference, "The spline has no usable tangent at this distance.", fields: .pathDistance)
        }
        return parameter
    }

    func segment(at t: Double, keepingEnd: Bool) -> Self {
        func lerp(_ a: Point2, _ b: Point2) -> Point2 { a + (b - a) * t }
        let a = lerp(start, first), b = lerp(first, second), c = lerp(second, end)
        let left = lerp(a, b), right = lerp(b, c), station = lerp(left, right)
        return keepingEnd ? Self(start: station, first: right, second: c, end: end)
            : Self(start: start, first: a, second: left, end: station)
    }
}

public struct SketchHinge: Equatable, Sendable {
    public let start: SIMD3<Double>, end: SIMD3<Double>, normal: SIMD3<Double>

    public init(start: SIMD3<Double>, end: SIMD3<Double>, normal: SIMD3<Double>) {
        self.start = start; self.end = end; self.normal = normal
    }

    /// Rotate the face frame around the directed edge by a signed angle in radians.
    public func frame(angle: Double) throws -> SketchFrame {
        try SketchParameters.validatePlaneAngle(angle)
        let axis = end - start, length = simd_length(axis)
        guard SketchFrame.validOrigin(start), SketchFrame.validOrigin(end), length > 0 else {
            throw GeometryFailure(.reference, "Choose a usable straight hinge edge.", fields: .edges)
        }
        let x = axis / length, normalLength = simd_length(normal)
        guard normalLength.isFinite, normalLength > 0 else {
            throw GeometryFailure(.reference, "The support face does not define a usable normal.", fields: .support)
        }
        let unit = normal / normalLength
        guard abs(simd_dot(unit, x)) <= sin(SketchSolver.angularTolerance) else {
            throw GeometryFailure(.reference, "Choose an edge that lies on the planar support.", fields: .edges)
        }
        let y = simd_normalize(simd_cross(unit, x))
        return SketchFrame(origin: start, xDirection: x, yDirection: cos(angle) * y + sin(angle) * simd_cross(x, y))
    }
}

public enum SketchProjection {
    public static func curve(_ edge: GeometryService.ProjectableEdge, in frame: SketchFrame,
                             coordinateSpace: SketchCoordinateSpace) throws -> Curve {
        func fail(_ message: String) -> GeometryFailure { .init(.reference, message, fields: .edges) }
        switch edge {
        case .line(let start, let end):
            return try curve(start: start, end: end, in: frame, coordinateSpace: coordinateSpace)
        case .spline(let start, let control1, let control2, let end):
            let a = localVector(start - frame.origin, in: frame), b = localVector(control1 - frame.origin, in: frame)
            let c = localVector(control2 - frame.origin, in: frame), d = localVector(end - frame.origin, in: frame)
            guard [a, b, c, d].allSatisfy(coordinateSpace.contains) else {
                throw fail("A projected spline control point falls outside this sketch's coordinate range.")
            }
            let projected = Curve.spline(start: a, control1: b, control2: c, end: d)
            guard projected.isValid(in: coordinateSpace) else {
                throw fail("The projected spline endpoints must stay at least 0.001 mm apart.")
            }
            return projected
        case .circle(let center, let normal, let startDirection, let radius, let sweep, let closed):
            let sourceLength = simd_length(normal), frameLength = simd_length(frame.normal)
            guard sourceLength.isFinite, sourceLength > 0, frameLength.isFinite, frameLength > 0 else {
                throw fail("The circular edge has no usable projection plane.")
            }
            let sourceNormal = normal / sourceLength, sketchNormal = frame.normal / frameLength
            guard simd_length(simd_cross(sourceNormal, sketchNormal)) <= sin(SketchSolver.angularTolerance) else {
                throw fail("Choose a circular edge in a plane parallel to this sketch.")
            }
            let localCenter = localVector(center - frame.origin, in: frame)
            guard coordinateSpace.contains(localCenter) else {
                throw fail("The projected center falls outside this sketch's coordinate range.")
            }
            guard Curve.supportedRadiusRange.contains(radius) else {
                throw fail("The circular edge's radius is outside the supported sketch range.")
            }
            if closed { return .circle(center: localCenter, radius: radius) }
            let localStart = localVector(startDirection, in: frame)
            let direction = simd_dot(sourceNormal, sketchNormal) < 0 ? -1.0 : 1.0
            let projected = Curve.arc(center: localCenter, radius: radius,
                                      startAngle: Curve.positiveAngle(atan2(localStart.y, localStart.x)),
                                      sweep: sweep * direction)
            guard localStart.x.isFinite, localStart.y.isFinite, simd_length(localStart) > 0,
                  projected.isValid(in: coordinateSpace) else { throw fail("The circular edge has no usable arc trim.") }
            return projected
        }
    }

    public static func curve(start: SIMD3<Double>, end: SIMD3<Double>, in frame: SketchFrame,
                             coordinateSpace: SketchCoordinateSpace) throws -> Curve {
        let a = localVector(start - frame.origin, in: frame), b = localVector(end - frame.origin, in: frame)
        guard coordinateSpace.contains(a), coordinateSpace.contains(b) else {
            throw GeometryFailure(.reference, "The projected edge falls outside this sketch's coordinate range.", fields: .edges)
        }
        let projected = Curve.line(a, b)
        guard projected.isValid(in: coordinateSpace) else {
            throw GeometryFailure(.reference, "The edge projects to less than 0.001 mm on this plane. Choose another edge.", fields: .edges)
        }
        return projected
    }

    public static func add(_ curve: Curve, id: CADID, to draft: inout SketchDraft, construction: Bool = true) throws {
        guard curve.isProfileEdge, curve.isValid(in: draft.coordinateSpace) else { throw invalidCurve }
        guard !draft.entities.contains(where: { $0.id == id }) else {
            throw SketchError.invalid("The sketch already contains this projected edge.")
        }
        draft.entities.append(SketchEntity(curve, construction: construction, id: id))
        if case .line(let start, let end) = curve {
            draft.constraints.append(.init(.fixPoint, [SketchRef(id, .start)], .point(start)))
            draft.constraints.append(.init(.fixPoint, [SketchRef(id, .end)], .point(end)))
        } else {
            draft.constraints.append(.init(.lockCurve, [SketchRef(id, .entity)]))
        }
    }

    public static func update(_ curve: Curve, entity: CADID, in draft: inout SketchDraft) throws {
        guard curve.isProfileEdge, curve.isValid(in: draft.coordinateSpace) else { throw invalidCurve }
        guard let entityIndex = draft.entities.firstIndex(where: { $0.id == entity }) else {
            throw SketchError.invalid("The projected curve is unavailable.")
        }
        let existing = draft.entities[entityIndex]
        guard curve.kind == existing.curve.kind else {
            let replacement = switch existing.curve.kind {
            case .line: "Choose a straight edge to replace the projected line."
            case .circle: "Choose a complete circular edge to replace the projected circle."
            case .arc: "Choose a circular arc to replace the projected arc."
            case .spline: "Choose a spline edge to replace the projected spline."
            case .point: "A sketch point cannot be a projected edge."
            }
            throw GeometryFailure(.reference, replacement, fields: .edges, sketchEntity: entity)
        }
        // A replacement cap can traverse the same curve backwards. Keep the sketch's
        // start and end anchors stable when replaying an equivalent source edge.
        let curve = existing.curve.coincidesWithWholeCurve(curve) ? existing.curve : curve
        let anchors = fixedConstraintIndices(for: existing, in: draft)
        guard !anchors.isEmpty else { throw SketchError.invalid("The projected curve is missing its source-controlled constraints.") }
        if case .line(let start, let end) = curve {
            draft.constraints[anchors[0]].value = .point(start)
            draft.constraints[anchors[1]].value = .point(end)
        }
        // A whole-curve lock reads its source-controlled definition from the solver's input draft.
        draft.entities[entityIndex].curve = curve
    }

    public static func fixedConstraints(for entity: CADID, in draft: SketchDraft) -> [CADID] {
        guard let curve = draft.entities.first(where: { $0.id == entity }) else { return [] }
        return fixedConstraintIndices(for: curve, in: draft).map { draft.constraints[$0].id }
    }

    public static func makeIndependent(_ entity: CADID, in draft: inout SketchDraft) {
        let ids = Set(fixedConstraints(for: entity, in: draft))
        draft.constraints.removeAll { ids.contains($0.id) }
    }

    private static func fixedConstraintIndices(for entity: SketchEntity, in draft: SketchDraft) -> [Int] {
        if entity.curve.kind != .line {
            let ref = SketchRef(entity.id, .entity)
            let matches = draft.constraints.indices.filter {
                draft.constraints[$0].kind == .lockCurve && draft.constraints[$0].refs == [ref] && draft.constraints[$0].value == nil
            }
            return matches.count == 1 ? matches : []
        }
        let matches = [SketchRef(entity.id, .start), SketchRef(entity.id, .end)].compactMap { ref -> Int? in
            let indices = draft.constraints.indices.filter { draft.constraints[$0].kind == .fixPoint && draft.constraints[$0].refs == [ref] }
            guard let index = indices.first, indices.count == 1, case .point? = draft.constraints[index].value else { return nil }
            return index
        }
        return matches.count == 2 ? matches : []
    }

    private static func localVector(_ vector: SIMD3<Double>, in frame: SketchFrame) -> Point2 {
        Point2(simd_dot(vector, frame.xDirection), simd_dot(vector, frame.yDirection))
    }
    private static var invalidCurve: SketchError { .invalid("The projected sketch edge has invalid geometry.") }
}

public struct BodyVersion: Hashable, Sendable {
    public let bodyId, featureId: CADID
    public init(_ bodyId: CADID, _ featureId: CADID) { self.bodyId = bodyId; self.featureId = featureId }
}

public enum FeatureInput: Equatable, Codable, Sendable {
    case datum(DatumPlane), profile(CADID), target(BodyVersion), tool(BodyVersion), face(BodyVersion, String), edge(BodyVersion, String)
    case vertex(BodyVersion, String)
    case pathNormal(CADID, CADID, SketchPathEndpoint)
    case projectedEdge(BodyVersion, String, CADID)
    case featureSource(CADID)

    public var producer: CADID? {
        switch self {
        case .datum: return nil
        case .profile(let id), .featureSource(let id), .pathNormal(let id, _, _): return id
        case .target(let v), .tool(let v), .face(let v, _), .edge(let v, _), .vertex(let v, _), .projectedEdge(let v, _, _):
            return v.featureId
        }
    }

    fileprivate var isProjectedEdge: Bool {
        if case .projectedEdge = self { return true }
        return false
    }

    private static let datumKeys: Set<String> = ["role", "kind", "plane"]
    private static let pathNormalKeys: Set<String> = ["role", "kind", "featureId", "entityId", "endpoint"]
    private static let featureKeys: Set<String> = ["role", "kind", "featureId"]
    private static let bodyKeys: Set<String> = ["role", "kind", "featureId", "bodyId"]
    private static let subshapeKeys: Set<String> = ["role", "kind", "featureId", "bodyId", "subshapeType", "provenanceKey"]
    private static let projectionKeys: Set<String> = ["role", "kind", "featureId", "bodyId", "subshapeType", "provenanceKey", "entityId"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        let role: String = try object.get("role"), kind: String = try object.get("kind")
        switch (role, kind) {
        case ("support", "datum"):
            try object.requireKeys(Self.datumKeys)
            self = .datum(try object.get("plane"))
        case ("support", "pathNormal"):
            try object.requireKeys(Self.pathNormalKeys)
            self = .pathNormal(try object.get("featureId"), try object.get("entityId"), try object.get("endpoint"))
        case ("profile", "feature"):
            try object.requireKeys(Self.featureKeys)
            self = .profile(try object.get("featureId"))
        case ("source", "feature"):
            try object.requireKeys(Self.featureKeys)
            self = .featureSource(try object.get("featureId"))
        case ("target", "body"), ("tool", "body"):
            try object.requireKeys(Self.bodyKeys)
            let body = BodyVersion(try object.get("bodyId"), try object.get("featureId"))
            self = role == "target" ? .target(body) : .tool(body)
        case ("support", "subshape"), ("edge", "subshape"), ("vertex", "subshape"), ("projection", "subshape"):
            try object.requireKeys(role == "projection" ? Self.projectionKeys : Self.subshapeKeys)
            let type: String = try object.get("subshapeType"), key: String = try object.get("provenanceKey")
            let expectedType = switch role { case "support": "face"; case "vertex": "vertex"; default: "edge" }
            guard type == expectedType, key.isProvenanceKey else { throw SketchError.invalid("Invalid subshape reference.") }
            let version = BodyVersion(try object.get("bodyId"), try object.get("featureId"))
            self = switch role {
            case "projection": .projectedEdge(version, key, try object.get("entityId"))
            case "support": .face(version, key)
            case "vertex": .vertex(version, key)
            default: .edge(version, key)
            }
        default: throw SketchError.invalid("Unsupported feature input.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        func header(_ role: String, _ kind: String) throws { try object.encode(role, forKey: "role"); try object.encode(kind, forKey: "kind") }
        func version(_ value: BodyVersion) throws { try object.encode(value.bodyId, forKey: "bodyId"); try object.encode(value.featureId, forKey: "featureId") }
        func subshape(_ role: String, _ type: String, _ target: BodyVersion, _ key: String) throws {
            try header(role, "subshape"); try object.encode(type, forKey: "subshapeType")
            try object.encode(key, forKey: "provenanceKey"); try version(target)
        }
        switch self {
        case .datum(let plane): try header("support", "datum"); try object.encode(plane, forKey: "plane")
        case .pathNormal(let path, let entity, let endpoint):
            try header("support", "pathNormal")
            try object.encode(path, forKey: "featureId"); try object.encode(entity, forKey: "entityId"); try object.encode(endpoint, forKey: "endpoint")
        case .profile(let id): try header("profile", "feature"); try object.encode(id, forKey: "featureId")
        case .featureSource(let id): try header("source", "feature"); try object.encode(id, forKey: "featureId")
        case .target(let target), .tool(let target):
            try header({ if case .tool = self { "tool" } else { "target" } }(), "body"); try version(target)
        case .face(let target, let key): try subshape("support", "face", target, key)
        case .edge(let target, let key): try subshape("edge", "edge", target, key)
        case .vertex(let target, let key): try subshape("vertex", "vertex", target, key)
        case .projectedEdge(let target, let key, let entity):
            try subshape("projection", "edge", target, key); try object.encode(entity, forKey: "entityId")
        }
    }
}

/// The generated outline stays in the sketch so file replay never requires a font.
public struct EngravingLabel: Codable, Equatable, Sendable {
    public var text, font: String
    public var height, offsetX, offsetY, angle: Double

    public init(text: String, font: String = "Helvetica-Bold", height: Double = 3,
                offsetX: Double = 0, offsetY: Double = 0, angle: Double = 0) {
        self.text = text; self.font = font; self.height = height
        self.offsetX = offsetX; self.offsetY = offsetY; self.angle = angle
    }

    public func validate() throws {
        guard (1...40).contains(text.utf16.count), !text.trimmingCharacters(in: .whitespaces).isEmpty,
              text.rangeOfCharacter(from: .controlCharacters) == nil, (1...128).contains(font.utf8.count),
              (0.1...1000).contains(height), (-360...360).contains(angle),
              abs(offsetX) <= 100_000, abs(offsetY) <= 100_000 else {
            throw SketchError.invalid("Use 1–40 printable characters, a 0.1–1000 mm cap height and a rotation within ±360°.")
        }
    }
}

public struct SketchParameters: Codable, Equatable, Sendable {
    public static let planeOffsetRange = ModelLimits.signedOffset
    public static let planeAngleRange = -Double.pi...Double.pi
    public static let pathAngleRange = ModelLimits.signedFullTurn
    public static let pathDistanceRange = 0.001...1_000_000.0

    /// The frame on the unshifted support, used to reattach to an edited face.
    /// A placed face support stores this frame in the source component's coordinates.
    public var frame: SketchFrame
    public var entities: [SketchEntity]
    public var constraints: [SketchConstraint]
    public var outlineOffsets: [SketchOutlineLink]
    public var rectangularPatterns: [SketchRectangularPattern]
    public var circularPatterns: [SketchCircularPattern]
    public var mirrorLinks: [SketchMirrorLink]
    public var planeOffset: Double
    public var planeAngle, pathAngle, pathDistance: Double?
    /// Projected entities that use the relative placement of their source and destination components.
    public var worldProjectedEdgeIDs: Set<CADID>
    /// Rebuild a single planar face support through the source-to-destination component pose.
    public var usesPlacedFaceSupport: Bool
    public var engraving: EngravingLabel?
    public var ornament: OrnamentRecipe?
    var hasLinkedCopies: Bool { !rectangularPatterns.isEmpty || !circularPatterns.isEmpty || !mirrorLinks.isEmpty }
    public var draft: SketchDraft {
        SketchDraft(entities: entities, constraints: constraints, outlineOffsets: outlineOffsets,
                    rectangularPatterns: rectangularPatterns, circularPatterns: circularPatterns, mirrorLinks: mirrorLinks)
    }

    public init(frame: SketchFrame, draft: SketchDraft, planeOffset: Double = 0,
                planeAngle: Double? = nil, pathAngle: Double? = nil, pathDistance: Double? = nil,
                worldProjectedEdgeIDs: Set<CADID> = [], usesPlacedFaceSupport: Bool = false) {
        self.frame = frame
        // Linked copies are rebuilt from the solved source on every replay.
        let derived = draft.linkedCopyEntities
        entities = derived.isEmpty ? draft.entities : draft.entities.filter { !derived.contains($0.id) }
        constraints = draft.constraints; outlineOffsets = draft.outlineOffsets
        rectangularPatterns = draft.rectangularPatterns; circularPatterns = draft.circularPatterns; mirrorLinks = draft.mirrorLinks
        self.planeOffset = planeOffset; self.planeAngle = planeAngle; self.pathAngle = pathAngle; self.pathDistance = pathDistance
        self.worldProjectedEdgeIDs = worldProjectedEdgeIDs
        self.usesPlacedFaceSupport = usesPlacedFaceSupport
    }

    private static let allowedKeys: Set<String> = [
        "frame", "entities", "constraints", "outlineOffsets", "rectangularPatterns",
        "circularPatterns", "mirrorLinks", "planeOffset", "planeAngle", "pathAngle", "pathDistance",
        "worldProjectedEdgeIDs", "usesPlacedFaceSupport", "engraving", "ornament"
    ]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        let entities: [SketchEntity] = try o.get("entities")
        let rectangular: [SketchRectangularPattern] = try o.getIfPresent("rectangularPatterns", default: [])
        let circular: [SketchCircularPattern] = try o.getIfPresent("circularPatterns", default: [])
        let mirrors: [SketchMirrorLink] = try o.get("mirrorLinks", default: [])
        let worldProjectedEdges: [CADID] = try o.get("worldProjectedEdgeIDs", default: [])
        guard Set(worldProjectedEdges).count == worldProjectedEdges.count else {
            throw SketchError.invalid("A sketch contains duplicate placed projection identities.")
        }
        let derived = Set(rectangular.flatMap(\.outputIDs)).union(circular.flatMap(\.outputIDs)).union(mirrors.flatMap(\.outputIDs))
        guard derived.isDisjoint(with: entities.lazy.map(\.id)) else {
            throw SketchError.invalid("A stored sketch must omit linked pattern and mirror copies.")
        }
        self.init(frame: try o.get("frame"),
                  draft: SketchDraft(entities: entities, constraints: try o.get("constraints"),
                                     outlineOffsets: try o.getIfPresent("outlineOffsets", default: []),
                                     rectangularPatterns: rectangular, circularPatterns: circular, mirrorLinks: mirrors),
                  planeOffset: try o.getIfPresent("planeOffset", default: 0),
                  planeAngle: try o.getIfPresent("planeAngle"), pathAngle: try o.getIfPresent("pathAngle"),
                  pathDistance: try o.getIfPresent("pathDistance"), worldProjectedEdgeIDs: Set(worldProjectedEdges),
                  usesPlacedFaceSupport: try o.get("usesPlacedFaceSupport", default: false))
        engraving = try o.getPresent("engraving")
        try engraving?.validate()
        ornament = try o.getPresent("ornament")
        try ornament?.validate()
        guard ornament == nil || engraving == nil else {
            throw SketchError.invalid("Keep text and ornament outlines on separate sketches.")
        }
        try Self.validatePlaneOffset(planeOffset)
        if let planeAngle { try Self.validatePlaneAngle(planeAngle) }
        if let pathAngle { try Self.validatePathAngle(pathAngle) }
        if let pathDistance { try Self.validatePathDistance(pathDistance) }
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(frame, forKey: "frame"); try o.encode(entities, forKey: "entities"); try o.encode(constraints, forKey: "constraints")
        try o.encodeIfNonEmpty(outlineOffsets, forKey: "outlineOffsets")
        try o.encodeIfNonEmpty(rectangularPatterns, forKey: "rectangularPatterns")
        try o.encodeIfNonEmpty(circularPatterns, forKey: "circularPatterns")
        try o.encodeIfNonEmpty(mirrorLinks, forKey: "mirrorLinks")
        try o.encodeIfNotDefault(planeOffset, default: 0, forKey: "planeOffset")
        try o.encodeIfPresent(planeAngle, forKey: "planeAngle"); try o.encodeIfPresent(pathAngle, forKey: "pathAngle")
        try o.encodeIfPresent(pathDistance, forKey: "pathDistance")
        if !worldProjectedEdgeIDs.isEmpty { try o.encode(worldProjectedEdgeIDs.sorted(), forKey: "worldProjectedEdgeIDs") }
        try o.encodeIfTrue(usesPlacedFaceSupport, forKey: "usesPlacedFaceSupport")
        try o.encodeIfPresent(engraving, forKey: "engraving")
        try o.encodeIfPresent(ornament, forKey: "ornament")
    }

    static func validatePlaneOffset(_ distance: Double) throws {
        try requireInRange(distance, planeOffsetRange, "Enter a sketch plane offset from −100,000 to 100,000 mm.", fields: .planeOffset)
    }
    public static func validatePlaneAngle(_ angle: Double) throws {
        try requireInRange(angle, planeAngleRange, "Enter a sketch plane angle from −180° to 180°.", fields: .planeAngle)
    }
    public static func validatePathAngle(_ angle: Double) throws {
        try requireInRange(angle, pathAngleRange, "Enter a path angle from −360° to 360°.", fields: .pathAngle)
    }

    public static func validatePathDistance(_ distance: Double) throws {
        try requireInRange(distance, pathDistanceRange, "Enter a path distance from 0.001 to 1,000,000 mm.", fields: .pathDistance)
    }
}

public struct RectangularCutPattern: Codable, Equatable, Sendable {
    public static let spacingMagnitude = ModelLimits.positiveLength
    public static let angleRange = SketchRectangularPattern.angleRange
    public let columns: Int, rows: Int
    public let columnSpacing: Double, rowSpacing: Double
    /// Signed counterclockwise rotation of the placement grid, in radians.
    /// The seed and the orientation of each copy are unchanged.
    public let angle: Double

    public init(columns: Int, rows: Int, columnSpacing: Double, rowSpacing: Double, angle: Double = 0) throws {
        let range = 1...CutPattern.maximumInstances
        guard range.contains(columns) else { throw ModelInputError("Enter a column count from 1 to \(range.upperBound).", fields: .columns) }
        guard range.contains(rows) else { throw ModelInputError("Enter a row count from 1 to \(range.upperBound).", fields: .rows) }
        guard (2...range.upperBound).contains(columns * rows) else {
            throw ModelInputError("Rows and columns must make 2 to \(range.upperBound) positions.", fields: .columns, .rows)
        }
        func validSpacing(_ spacing: Double, count: Int) -> Bool {
            count == 1 ? spacing == 0 : Self.spacingMagnitude.contains(abs(spacing))
        }
        guard validSpacing(columnSpacing, count: columns) else {
            throw ModelInputError("Use a column step with magnitude 0.001 to 100,000 mm on a repeated axis.", fields: .columnSpacing)
        }
        guard validSpacing(rowSpacing, count: rows) else {
            throw ModelInputError("Use a row step with magnitude 0.001 to 100,000 mm on a repeated axis.", fields: .rowSpacing)
        }
        self.angle = try requireInRange(angle, Self.angleRange, "Enter a grid angle from −360° to 360°.", fields: .gridAngle)
        self.columns = columns; self.rows = rows; self.columnSpacing = columnSpacing; self.rowSpacing = rowSpacing
    }

    public static func axes(angle: Double) -> (column: Point2, row: Point2) {
        SketchRectangularPattern.axes(angle: angle)
    }

    /// Grid indices start at zero. Signs belong to the spacings, not the axes.
    public func offset(row: Int, column: Int) -> Point2 {
        let step = Point2(Double(column) * columnSpacing, Double(row) * rowSpacing)
        guard angle != 0 else { return step }
        let basis = Self.axes(angle: angle)
        return step.x * basis.column + step.y * basis.row
    }

    func displacement(row: Int, column: Int, in frame: SketchFrame) -> SIMD3<Double> {
        let step = offset(row: row, column: column)
        return step.x * frame.xDirection + step.y * frame.yDirection
    }

    private static let allowedKeys: Set<String> = ["columns", "rows", "columnSpacing", "rowSpacing", "angle"]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(columns: o.get("columns"), rows: o.get("rows"), columnSpacing: o.get("columnSpacing"),
                      rowSpacing: o.get("rowSpacing"), angle: o.get("angle", default: 0))
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(columns, forKey: "columns"); try o.encode(rows, forKey: "rows")
        try o.encode(columnSpacing, forKey: "columnSpacing"); try o.encode(rowSpacing, forKey: "rowSpacing")
        try o.encodeIfNotDefault(angle, default: 0, forKey: "angle")
    }
}

public struct CircularCutPattern: Equatable, Sendable {
    public let count: Int, center: Point2, sweep: Double

    public init(count: Int, center: Point2, sweep: Double) throws {
        guard (2...CutPattern.maximumInstances).contains(count) else {
            throw ModelInputError("A circular pattern needs 2 to \(CutPattern.maximumInstances) positions.", fields: .instances)
        }
        try requireInRange(abs(sweep), ModelLimits.sweepAngle, "Enter a nonzero sweep up to 360° in either direction.", fields: .sweep)
        self.count = count; self.center = center; self.sweep = sweep
        try validateCenter(in: .planarFace)
    }

    public func validateCenter(in coordinates: SketchCoordinateSpace) throws {
        let limit = coordinates.coordinateLimit, label = Int(limit).formatted()
        guard abs(center.x) <= limit else { throw ModelInputError("Enter a pattern center X within ±\(label) mm.", fields: .patternCenterX) }
        guard abs(center.y) <= limit else { throw ModelInputError("Enter a pattern center Y within ±\(label) mm.", fields: .patternCenterY) }
    }

    private var isFullTurn: Bool { abs(sweep) == 2 * .pi }
    public var angularStep: Double { sweep / Double(isFullTurn ? count : count - 1) }

    public func angle(at position: Int) -> Double {
        !isFullTurn && position == count - 1 ? sweep : angularStep * Double(position)
    }
}

public enum HolePatternPosition: Codable, Hashable, Sendable {
    // Authored addresses are one-based and do not depend on the current grid width.
    case rectangular(row: Int, column: Int)
    case circular(instance: Int)

    public var title: String {
        switch self { case .rectangular(let row, let column): "Row \(row), Column \(column)"; case .circular(let instance): "Instance \(instance)" }
    }
    public var isSeed: Bool {
        switch self { case .rectangular(row: 1, column: 1), .circular(instance: 1): true; default: false }
    }
    fileprivate var archiveOrder: (Int, Int) {
        switch self { case .rectangular(let row, let column): (row, column); case .circular(let instance): (1, instance) }
    }

    fileprivate func canOmit(in pattern: CutPattern?) -> Bool {
        guard let pattern, !isSeed else { return false }
        let supported = 1...CutPattern.maximumInstances
        switch (self, pattern) {
        case (.rectangular(let row, let column), .rectangular):
            return supported.contains(row) && supported.contains(column) && row * column <= supported.upperBound
        case (.circular(let instance), .circular): return supported.contains(instance)
        default: return false
        }
    }

    private static let circularKeys: Set<String> = ["instance"]
    private static let rectangularKeys: Set<String> = ["row", "column"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        if object.contains("instance") {
            try object.requireKeys(Self.circularKeys)
            self = .circular(instance: try object.get("instance"))
        } else {
            try object.requireKeys(Self.rectangularKeys)
            self = .rectangular(row: try object.get("row"), column: try object.get("column"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        switch self {
        case .rectangular(let row, let column): try object.encode(row, forKey: "row"); try object.encode(column, forKey: "column")
        case .circular(let instance): try object.encode(instance, forKey: "instance")
        }
    }
}

public enum CutPattern: Codable, Equatable, Sendable {
    public static let maximumInstances = 100
    case rectangular(RectangularCutPattern)
    case circular(CircularCutPattern)

    public var holePositions: [HolePatternPosition] {
        switch self {
        case .rectangular(let grid):
            (1...grid.rows).flatMap { row in (1...grid.columns).map { .rectangular(row: row, column: $0) } }
        case .circular(let circle):
            (1...circle.count).map { .circular(instance: $0) }
        }
    }

    private static let circularKeys: Set<String> = ["kind", "count", "center", "sweep"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        if !object.contains("kind") { self = .rectangular(try RectangularCutPattern(from: decoder)); return }
        guard try object.get("kind") as String == "circular" else { throw SketchError.invalid("Unsupported pattern type.") }
        try object.requireKeys(Self.circularKeys)
        self = .circular(try CircularCutPattern(count: object.get("count"), center: object.get("center"), sweep: object.get("sweep")))
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .rectangular(let pattern): try pattern.encode(to: encoder)
        case .circular(let pattern):
            var object = encoder.container(keyedBy: WireKey.self)
            try object.encode("circular", forKey: "kind"); try object.encode(pattern.count, forKey: "count")
            try object.encode(pattern.center, forKey: "center"); try object.encode(pattern.sweep, forKey: "sweep")
        }
    }
}

extension CutPattern {
    public struct InstanceTransform: Equatable, Sendable {
        let pivot: Point2, translation: Point2
        let angle: Double

        public func apply(to point: Point2) -> Point2 {
            guard angle != 0 else { return point + translation }
            let offset = point - pivot, c = cos(angle), s = sin(angle)
            return pivot + Point2(offset.x * c - offset.y * s, offset.x * s + offset.y * c)
        }

        func apply(to frame: SketchFrame) -> SketchFrame {
            guard angle != 0 else {
                return SketchFrame(origin: frame.world(translation), xDirection: frame.xDirection, yDirection: frame.yDirection)
            }
            let c = cos(angle), s = sin(angle)
            let x = c * frame.xDirection + s * frame.yDirection, y = c * frame.yDirection - s * frame.xDirection
            return SketchFrame(origin: frame.world(pivot) - pivot.x * x - pivot.y * y, xDirection: x, yDirection: y)
        }
    }

    public var instanceTransforms: [InstanceTransform] {
        switch self {
        case .rectangular(let grid):
            (0..<grid.rows).flatMap { row in
                (0..<grid.columns).map { col in
                    InstanceTransform(pivot: .zero, translation: grid.offset(row: row, column: col), angle: 0)
                }
            }
        case .circular(let circle):
            (0..<circle.count).map { InstanceTransform(pivot: circle.center, translation: .zero, angle: circle.angle(at: $0)) }
        }
    }
}

public enum BodyCopyResult: String, CaseIterable, Codable, Sendable {
    case newBody, joinSource
    public var title: String { self == .newBody ? "New Body" : "Join Source" }
}

public struct FeatureRepeatParameters: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Equatable, Sendable { case cut, join }
    public enum Arrangement: String, Codable, CaseIterable, Sendable { case linearX, linearY, circular }
    public static let instanceCount = 2...32

    public let mode: Mode, arrangement: Arrangement, count: Int
    public let spacing: Double, center: Point2, sweep: Double
    public let cutPattern: CutPattern

    /// Counterclockwise rotation of the chosen linear axis in the placed
    /// source frame. The spacing remains signed along that rotated axis.
    public var gridAngle: Double {
        if case .rectangular(let grid) = cutPattern { return grid.angle }
        return 0
    }

    var countField: ModelInputError.Field {
        switch arrangement { case .linearX: .columns; case .linearY: .rows; case .circular: .instances }
    }

    var spacingField: ModelInputError.Field { arrangement == .linearY ? .rowSpacing : .columnSpacing }

    public init(mode: Mode, arrangement: Arrangement, count: Int, spacing: Double = 0,
                center: Point2 = .zero, sweep: Double = 0, gridAngle: Double = 0) throws {
        self.mode = mode; self.arrangement = arrangement; self.count = count
        self.spacing = spacing; self.center = center; self.sweep = sweep
        let linearY = arrangement == .linearY
        guard Self.instanceCount.contains(count) else {
            throw ModelInputError("Enter 2 to 32 positions, including the source.",
                                  fields: arrangement == .circular ? .instances : (linearY ? .rows : .columns))
        }
        switch arrangement {
        case .circular:
            guard spacing == 0 else { throw ModelInputError("Linear spacing requires a linear arrangement.", fields: .columnSpacing) }
            guard gridAngle == 0 else { throw ModelInputError("Grid angle requires a linear arrangement.", fields: .gridAngle) }
            cutPattern = .circular(try CircularCutPattern(count: count, center: center, sweep: sweep))
        case .linearX, .linearY:
            guard center == .zero, sweep == 0 else {
                throw ModelInputError("Pattern center and sweep require a circular arrangement.", fields: .patternCenterX, .patternCenterY, .sweep)
            }
            cutPattern = .rectangular(try RectangularCutPattern(columns: linearY ? 1 : count, rows: linearY ? count : 1,
                                                               columnSpacing: linearY ? 0 : spacing, rowSpacing: linearY ? spacing : 0,
                                                               angle: gridAngle))
        }
    }

    private static let circularKeys: Set<String> = ["mode", "arrangement", "count", "center", "sweep"]
    private static let linearKeys: Set<String> = ["mode", "arrangement", "count", "spacing", "gridAngle"]

    public init(from decoder: Decoder) throws {
        let o = try decoder.container(keyedBy: WireKey.self), arrangement: Arrangement = try o.get("arrangement")
        try o.requireKeys(arrangement == .circular ? Self.circularKeys : Self.linearKeys)
        if arrangement == .circular {
            try self.init(mode: o.get("mode"), arrangement: arrangement, count: o.get("count"),
                          center: o.get("center"), sweep: o.get("sweep"))
        } else {
            try self.init(mode: o.get("mode"), arrangement: arrangement, count: o.get("count"),
                          spacing: o.get("spacing"), gridAngle: o.get("gridAngle", default: 0))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(mode, forKey: "mode"); try o.encode(arrangement, forKey: "arrangement"); try o.encode(count, forKey: "count")
        if arrangement == .circular { try o.encode(center, forKey: "center"); try o.encode(sweep, forKey: "sweep") }
        else { try o.encode(spacing, forKey: "spacing"); try o.encodeIfNotDefault(gridAngle, default: 0, forKey: "gridAngle") }
    }
}

public struct BodyPatternParameters: Codable, Equatable, Sendable {
    public typealias Result = BodyCopyResult

    public let plane: DatumPlane?
    public let faceFrame: SketchFrame?
    public let pattern: CutPattern
    public let result: Result
    public let keepOrientation: Bool
    /// A pattern of rolling elements may belong to one purchased bearing.
    public let samePurchase: Bool
    /// A signed rise per position along the pattern normal. In helical mode
    /// the circular angle specifies the rotation between consecutive positions.
    public let axialStep: Double?
    public static let axialStepMagnitude = 0.001...100_000.0
    /// One-based addresses survive temporary changes to the pattern dimensions.
    public let omittedPositions: Set<HolePatternPosition>

    public var orderedOmissions: [HolePatternPosition] { omittedPositions.sorted { $0.archiveOrder < $1.archiveOrder } }

    public init(plane: DatumPlane, pattern: CutPattern, result: Result = .newBody, keepOrientation: Bool = false,
                axialStep: Double? = nil, omittedPositions: Set<HolePatternPosition> = [], samePurchase: Bool = false) throws {
        try self.init(plane: plane, faceFrame: nil, pattern: pattern, result: result,
                      keepOrientation: keepOrientation, axialStep: axialStep, omittedPositions: omittedPositions, samePurchase: samePurchase)
    }

    public init(faceFrame: SketchFrame, pattern: CutPattern, result: Result = .newBody, keepOrientation: Bool = false,
                axialStep: Double? = nil, omittedPositions: Set<HolePatternPosition> = [], samePurchase: Bool = false) throws {
        try self.init(plane: nil, faceFrame: faceFrame, pattern: pattern, result: result,
                      keepOrientation: keepOrientation, axialStep: axialStep, omittedPositions: omittedPositions, samePurchase: samePurchase)
    }

    private init(plane: DatumPlane?, faceFrame: SketchFrame?, pattern: CutPattern, result: Result,
                 keepOrientation: Bool, axialStep: Double?, omittedPositions: Set<HolePatternPosition>, samePurchase: Bool) throws {
        guard (plane == nil) != (faceFrame == nil) else { throw SketchError.invalid("A body pattern requires one datum plane or face frame.") }
        if let faceFrame, !faceFrame.isValid { throw SketchError.invalid("Invalid body pattern face frame.") }
        if case .circular(let circular) = pattern { try circular.validateCenter(in: plane == nil ? .planarFace : .datum) }
        else if keepOrientation { throw SketchError.invalid("Keep Orientation requires a circular body pattern.") }
        guard omittedPositions.count <= CutPattern.maximumInstances,
              omittedPositions.allSatisfy({ $0.canOmit(in: pattern) }) else {
            throw SketchError.invalid("Omit only copy positions in this body pattern. The source must stay active.")
        }
        if let axialStep {
            guard case .circular = pattern else {
                throw ModelInputError("Choose a circular layout for a helical pattern.", fields: .axialStep)
            }
            guard Self.axialStepMagnitude.contains(abs(axialStep)) else {
                throw ModelInputError("Enter an axial step with magnitude from 0.001 to 100,000 mm.", fields: .axialStep)
            }
        }
        self.samePurchase = samePurchase
        self.axialStep = axialStep
        self.keepOrientation = keepOrientation
        self.omittedPositions = omittedPositions
        self.plane = plane; self.faceFrame = faceFrame; self.pattern = pattern; self.result = result
    }

    private static let allowedKeys: Set<String> = ["plane", "faceFrame", "pattern", "result", "keepOrientation", "axialStep", "omittedPositions", "samePurchase"]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        let omissions: [HolePatternPosition] = try o.get("omittedPositions", default: [])
        guard Set(omissions).count == omissions.count else { throw SketchError.invalid("Duplicate body pattern omission.") }
        try self.init(plane: o.getPresent("plane"), faceFrame: o.getPresent("faceFrame"), pattern: o.get("pattern"),
                      result: o.get("result", default: .newBody), keepOrientation: o.get("keepOrientation", default: false),
                      axialStep: o.getPresent("axialStep"), omittedPositions: Set(omissions),
                      samePurchase: o.get("samePurchase", default: false))
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encodeIfPresent(plane, forKey: "plane"); try o.encodeIfPresent(faceFrame, forKey: "faceFrame")
        try o.encode(pattern, forKey: "pattern"); try o.encodeIfTrue(keepOrientation, forKey: "keepOrientation")
        try o.encodeIfTrue(samePurchase, forKey: "samePurchase")
        try o.encodeIfPresent(axialStep, forKey: "axialStep")
        try o.encodeIfNonEmpty(orderedOmissions, forKey: "omittedPositions")
        try o.encodeIfNotDefault(result, default: .newBody, forKey: "result")
    }

    struct Placement: Sendable {
        enum Motion: Sendable {
            case rigid(RigidTransform)
            case rotate(origin: SIMD3<Double>, normal: SIMD3<Double>, angle: Double)
            case oriented(rotation: simd_quatd, translation: SIMD3<Double>)
        }
        let provenanceKey: String, label: String, motion: Motion
        var helical = false
    }

    func copies(of source: EvaluatedBody, in frame: SketchFrame) throws -> [Placement] {
        let prefix = "pattern/\(source.id)"
        switch pattern {
        case .rectangular(let grid):
            var copies: [Placement] = []
            for row in 0..<grid.rows {
                for column in 0..<grid.columns where row != 0 || column != 0 {
                    guard !omittedPositions.contains(.rectangular(row: row + 1, column: column + 1)) else { continue }
                    let translation = grid.displacement(row: row, column: column, in: frame)
                    copies.append(Placement(provenanceKey: "\(prefix)/rectangular/\(row)/\(column)",
                                            label: "Row \(row + 1), column \(column + 1)",
                                            motion: .rigid(RigidTransform(translation: translation))))
                }
            }
            return copies
        case .circular(let circle):
            // Project the source bounds center into the pattern plane. Only
            // this point orbits when the copies keep their authored axes.
            let bounds = source.scene.properties
            let relative = (bounds.minimum + bounds.maximum) * 0.5 - frame.world(circle.center)
            let radial = Point2(simd_dot(relative, frame.xDirection), simd_dot(relative, frame.yDirection))
            if keepOrientation && axialStep == nil && hypot(radial.x, radial.y) < 1e-7 {
                throw GeometryFailure(.invalidInput, "Move the pattern center away from the source center to keep orientation.",
                                      fields: .patternCenterX, .patternCenterY)
            }
            // Reduce in turns so repeated cardinal steps stay exact even at
            // the far end of a long helix.
            let turnsPerStep = circle.sweep / (2 * Double.pi)
            return (1..<circle.count).compactMap { position in
                guard !omittedPositions.contains(.circular(instance: position + 1)) else { return nil }
                let index = Double(position)
                let angle = axialStep == nil ? circle.angle(at: position) : (turnsPerStep * index).remainder(dividingBy: 1) * (2 * .pi)
                let rise = frame.normal * ((axialStep ?? 0) * index)
                let motion: Placement.Motion
                if keepOrientation {
                    let shift = Self.rotated(radial, by: angle) - radial
                    let translation = shift.x * frame.xDirection + shift.y * frame.yDirection
                    motion = .rigid(RigidTransform(translation: translation + rise))
                } else if plane != nil {
                    let movedCenter = Self.rotated(circle.center, by: angle)
                    let translation = frame.world(circle.center - movedCenter) + rise
                    motion = .rigid(RigidTransform(rotation: frame.normal * angle, translation: translation))
                } else if axialStep != nil {
                    let origin = frame.world(circle.center)
                    let rotation = simd_quatd(angle: angle, axis: simd_normalize(frame.normal))
                    motion = .oriented(rotation: rotation, translation: origin - rotation.act(origin) + rise)
                } else {
                    motion = .rotate(origin: frame.world(circle.center), normal: frame.normal, angle: angle)
                }
                return Placement(provenanceKey: "\(prefix)/circular/\(position)", label: "Position \(position + 1)",
                                 motion: motion, helical: axialStep != nil)
            }
        }
    }

    private static func rotated(_ point: Point2, by angle: Double) -> Point2 {
        let quarterTurn = Double.pi / 2
        let turns = (angle / quarterTurn).rounded()
        // Match OCCT's exact world-axis quarter turns at the modeling envelope.
        if angle == turns * quarterTurn {
            switch Int(turns) & 3 {
            case 1: return Point2(-point.y, point.x)
            case 2: return Point2(-point.x, -point.y)
            case 3: return Point2(point.y, -point.x)
            default: return point
            }
        }
        let cosine = cos(angle), sine = sin(angle)
        return Point2(cosine * point.x - sine * point.y, sine * point.x + cosine * point.y)
    }
}

public struct BodyMirrorParameters: Codable, Equatable, Sendable {
    public typealias Result = BodyCopyResult
    public static let offsetRange = ModelLimits.signedOffset
    public let offset: Double
    public let result: Result

    public init(offset: Double, result: Result = .newBody) throws {
        self.offset = try requireInRange(offset, Self.offsetRange, "Enter a mirror plane offset from −100,000 to 100,000 mm.", fields: .amount)
        self.result = result
    }

    private static let allowedKeys: Set<String> = ["offset", "result"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(offset: o.get("offset"), result: o.get("result", default: .newBody))
    }
    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(offset, forKey: "offset"); try o.encodeIfNotDefault(result, default: .newBody, forKey: "result")
    }
}

public struct BodySplitParameters: Codable, Equatable, Sendable {
    public enum Result: String, Codable, CaseIterable, Sendable {
        case both, keepPositive, keepNegative
        public var title: String {
            switch self { case .both: "Keep Both"; case .keepPositive: "Keep Positive"; case .keepNegative: "Keep Negative" }
        }
    }

    public static let offsetRange = ModelLimits.signedOffset
    public let offset: Double, result: Result

    public init(offset: Double, result: Result = .both) throws {
        self.offset = try requireInRange(offset, Self.offsetRange, "Enter a split plane offset from −100,000 to 100,000 mm.", fields: .amount)
        self.result = result
    }
    private static let allowedKeys: Set<String> = ["offset", "result"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(offset: o.get("offset"), result: o.get("result", default: .both))
    }
    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(offset, forKey: "offset"); try o.encodeIfNotDefault(result, default: .both, forKey: "result")
    }
    static func positiveOutputKey(for source: CADID) -> String { "split/\(source)/positive" }
}

public struct ShellParameters: Codable, Equatable, Sendable {
    public static let maxOpenings = 16
    public static let maxWalls = 16
    /// One distance per retained face following the opening inputs.
    public let wallThicknesses: [Double]?
    public static let thicknessRange = ModelLimits.positiveLength
    /// Wall thickness in millimeters.
    public let thickness: Double
    /// Independent floor thickness in millimeters. A uniform shell inherits the wall thickness.
    public let floorThickness: Double?
    /// A two-sided wall measures thickness inward and outwardThickness outward.
    public let outwardThickness: Double?
    public let mounts: Mounts?
    public let rim: Rim?
    public var effectiveFloorThickness: Double { floorThickness ?? thickness }

    /// Absent on the original analytic enclosure feature.
    public enum Method: String, Codable, CaseIterable, Sendable {
        case offset, outward, sealedInward, sealedOutward
        case thickenInward, thickenOutward, thickenSymmetric, thickenTwoSided, roundedOutward
        public var isThickening: Bool {
            switch self {
            case .thickenInward, .thickenOutward, .thickenSymmetric, .thickenTwoSided: true
            case .offset, .outward, .sealedInward, .sealedOutward, .roundedOutward: false
            }
        }
        public var isSealed: Bool { self == .sealedInward || self == .sealedOutward }
        public var allowsWallOverrides: Bool { self == .offset || self == .outward || isSealed }
        public var isOutward: Bool { self == .outward || self == .sealedOutward || self == .thickenOutward || self == .roundedOutward }
    }
    public let method: Method?

    public init(thickness: Double, floorThickness: Double? = nil, method: Method? = nil,
                outwardThickness: Double? = nil, mounts: Mounts? = nil, rim: Rim? = nil,
                wallThicknesses: [Double]? = nil) throws {
        if let walls = wallThicknesses {
            guard method?.allowsWallOverrides == true, (1...Self.maxWalls).contains(walls.count) else {
                throw ModelInputError("Use up to 16 independent walls on a General Offset shell with sharp corners.", fields: .support)
            }
            for (index, wall) in walls.enumerated() {
                try requireInRange(wall, Self.thicknessRange, "Enter a wall thickness from 0.001 to 100,000 mm.", fields: .shellWall(index))
            }
        }
        self.wallThicknesses = wallThicknesses
        guard method == nil || rim == nil else {
            throw ModelInputError("Lip and groove require an Enclosure shell.", fields: .support)
        }
        self.rim = rim
        guard method == nil || mounts == nil else {
            throw ModelInputError("Mounting bosses require an Enclosure shell. Remove the mounts before changing methods.", fields: .support)
        }
        self.mounts = mounts
        guard method == nil || floorThickness == nil else {
            throw ModelInputError("Use an independent wall instead of a floor dimension in General Offset.", fields: .floorThickness)
        }
        self.method = method
        guard (method == .thickenTwoSided) == (outwardThickness != nil) else {
            throw ModelInputError("Enter an outward thickness only for Two Sides.", fields: .outwardThickness)
        }
        self.outwardThickness = try outwardThickness.map {
            try requireInRange($0, Self.thicknessRange, "Enter an outward thickness from 0.001 to 100,000 mm.", fields: .outwardThickness)
        }
        self.thickness = try requireInRange(thickness, Self.thicknessRange, "Enter a shell thickness from 0.001 to 100,000 mm.", fields: .amount)
        if let floorThickness {
            try requireInRange(floorThickness, Self.thicknessRange, "Enter a floor thickness from 0.001 to 100,000 mm.", fields: .floorThickness)
        }
        self.floorThickness = floorThickness
        try mounts?.validate(floor: floorThickness ?? thickness)
        try rim?.validate(wall: thickness)
    }

    private static let allowedKeys: Set<String> = ["thickness", "floorThickness", "method", "outwardThickness", "mounts", "rim", "wallThicknesses"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(thickness: object.get("thickness"), floorThickness: object.getIfPresent("floorThickness"),
                      method: object.getPresent("method"), outwardThickness: object.getPresent("outwardThickness"),
                      mounts: object.getPresent("mounts"), rim: object.getPresent("rim"), wallThicknesses: object.getPresent("wallThicknesses"))
    }
}

extension ShellParameters {
    /// A matching pair shares the lip width and height. The groove provides
    /// clearance on each side of the tongue and beyond its tip.
    public struct Rim: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case lip, groove }
        public var kind: Kind
        public var width, height, clearance, endClearance: Double
        public var span: Double { width + 2 * clearance }
        public var extent: Double { height + endClearance }

        public init(kind: Kind, width: Double, height: Double, clearance: Double = 0, endClearance: Double = 0) {
            self.kind = kind; self.width = width; self.height = height
            self.clearance = clearance; self.endClearance = endClearance
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.wireContainer(requiring: ["kind", "width", "height", "clearance", "endClearance"])
            try self.init(kind: c.get("kind"), width: c.get("width"), height: c.get("height"),
                          clearance: c.getPresent("clearance") ?? 0, endClearance: c.getPresent("endClearance") ?? 0)
        }
        func validate(wall: Double) throws {
            guard (0.01...100_000).contains(width), (0.01...100_000).contains(height) else {
                throw ModelInputError("Use a lip at least 0.01 mm wide and 0.01 mm high.", fields: .rimWidth, .rimHeight)
            }
            guard (0...100_000).contains(clearance), (0...100_000).contains(endClearance),
                  kind == .groove || (clearance == 0 && endClearance == 0) else {
                throw ModelInputError("Set nonnegative clearances on the groove only.", fields: .rimClearance, .rimEndClearance)
            }
            guard wall - span >= 0.02 - 1e-9 else {
                throw ModelInputError("Leave at least 0.01 mm of wall on each side. Narrow the lip or reduce the side clearance.",
                                      fields: .amount, .rimWidth, .rimClearance)
            }
        }
    }

    /// A centered array on the inner floor. All dimensions are in millimeters.
    public struct Mounts: Codable, Equatable, Sendable {
        public var columns, rows: Int
        public var pitchX, pitchY, diameter, height, ribLength, pilotDiameter, pilotDepth: Double

        public init(columns: Int = 2, rows: Int = 2, pitchX: Double = 40, pitchY: Double = 24,
                    diameter: Double = 8, height: Double = 8, ribLength: Double = 3,
                    pilotDiameter: Double = 3, pilotDepth: Double = 6) {
            self.columns = columns; self.rows = rows; self.pitchX = pitchX; self.pitchY = pitchY
            self.diameter = diameter; self.height = height; self.ribLength = ribLength
            self.pilotDiameter = pilotDiameter; self.pilotDepth = pilotDepth
        }

        private static let allowedKeys: Set<String> = [
            "columns", "rows", "pitchX", "pitchY", "diameter", "height", "ribLength", "pilotDiameter", "pilotDepth"
        ]

        public init(from decoder: Decoder) throws {
            let c = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(columns: c.get("columns"), rows: c.get("rows"), pitchX: c.get("pitchX"), pitchY: c.get("pitchY"),
                          diameter: c.get("diameter"), height: c.get("height"), ribLength: c.get("ribLength"),
                          pilotDiameter: c.get("pilotDiameter"), pilotDepth: c.get("pilotDepth"))
        }

        public func ribThickness(wall: Double) -> Double { min(wall * 0.6, diameter / 3) }

        func validate(floor: Double) throws {
            guard (1...16).contains(columns), (1...16).contains(rows), columns * rows <= 16 else {
                throw ModelInputError("Use one to sixteen mounting bosses in total.", fields: .columns, .rows)
            }
            guard (0.1...100_000).contains(diameter), (0.1...100_000).contains(height),
                  ribLength == 0 || (0.1...100_000).contains(ribLength) else {
                throw ModelInputError("Boss diameter and height must be at least 0.1 mm. Use zero rib length to omit ribs.", fields: .amount)
            }
            let span = diameter + 2 * ribLength
            for (count, pitch, axis) in [(columns, pitchX, "X"), (rows, pitchY, "Y")] {
                guard (0...100_000).contains(pitch), count == 1 || pitch >= span + 0.01 else {
                    throw ModelInputError("Increase \(axis) pitch to clear the bosses and ribs by at least 0.01 mm.",
                                          fields: axis == "X" ? .columnSpacing : .rowSpacing)
                }
            }
            guard pilotDiameter != 0 || pilotDepth != 0 else { return }
            guard (0.01...(diameter - 0.02)).contains(pilotDiameter), pilotDepth >= 0.01 else {
                throw ModelInputError("Keep the pilot inside the boss with at least 0.01 mm of material on each side. Set diameter and depth to zero for a solid boss.", fields: .diameter)
            }
            guard pilotDepth <= height + floor - 0.01 else {
                throw ModelInputError("Pilot breaks through the floor or leaves less than 0.01 mm. Reduce pilot depth or increase boss height or floor thickness.", fields: .blindDepth)
            }
        }
    }
}


public struct LocalFaceParameters: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, Sendable {
        case move, heal, remove, replace, wrap, diameter, tilt, boreLayout, fullRound, faceBlend, curvatureBlend, ribs
        public var title: String {
            switch self {
            case .move: "Move Face"; case .heal: "Heal Hole"; case .remove: "Delete and Heal"
            case .replace: "Replace Face"; case .wrap: "Wrap"; case .diameter: "Change Diameter"
            case .tilt: "Tilt Face"; case .boreLayout: "Bore Layout"
            case .fullRound: "Full Round"; case .faceBlend: "Face Blend"; case .ribs: "Corner Ribs"; case .curvatureBlend: "Curvature Blend"
            }
        }
    }
    public struct Tilt: Codable, Equatable, Sendable {
        /// Angle and heading are in radians. Offset is measured from the face centroid in mm.
        public let angle, heading, pivotOffset: Double
        public init(angle: Double, heading: Double = 0, pivotOffset: Double = 0) {
            self.angle = angle; self.heading = heading; self.pivotOffset = pivotOffset
        }
    }
    public struct BoreLayout: Codable, Equatable, Sendable {
        /// Authored XYZ millimeters. A nonzero sweep in radians selects a circular array.
        public var offset, pitch, pivot: SIMD3<Double>
        public var copies: Int
        public var sweep: Double
        public init(offset: SIMD3<Double> = .zero, copies: Int = 1, pitch: SIMD3<Double> = .zero,
                    pivot: SIMD3<Double> = .zero, sweep: Double = 0) {
            self.offset = offset; self.copies = copies; self.pitch = pitch; self.pivot = pivot; self.sweep = sweep
        }
    }
    public let bore: BoreLayout?
    public let tilt: Tilt?
    public let diameter: Double?
    public let relief: WrappedRelief?
    public struct Ribs: Codable, Equatable, Sendable {
        public var reach, rise, thickness: Double
        public var count: Int
        public init(reach: Double, rise: Double, thickness: Double, count: Int = 1) {
            self.reach = reach; self.rise = rise; self.thickness = thickness; self.count = count
        }
    }
    public let ribs: Ribs?
    public let secondSetback, endScale: Double?
    public let operation: Operation
    public let distance: Double?
    public init(operation: Operation, distance: Double? = nil, relief: WrappedRelief? = nil,
                diameter: Double? = nil, tilt: Tilt? = nil, bore: BoreLayout? = nil, ribs: Ribs? = nil,
                secondSetback: Double? = nil, endScale: Double? = nil) throws {
        guard operation == .curvatureBlend || (secondSetback == nil && endScale == nil) else {
            throw SketchError.invalid("Only Curvature Blend takes a second setback or end scale.")
        }
        self.secondSetback = secondSetback
        self.endScale = endScale
        guard (operation == .ribs) == (ribs != nil) else { throw SketchError.invalid("Only Corner Ribs takes a rib layout.") }
        self.ribs = ribs
        guard (operation == .boreLayout) == (bore != nil) else { throw SketchError.invalid("Only Bore Layout takes a bore pattern.") }
        self.bore = bore
        guard (operation == .diameter) == (diameter != nil), (operation == .tilt) == (tilt != nil) else {
            throw SketchError.invalid("Use diameter only for Change Diameter and angle settings only for Tilt Face.")
        }
        self.diameter = diameter; self.tilt = tilt
        guard operation == .wrap || relief == nil else { throw SketchError.invalid("Only Wrap accepts a relief.") }
        self.relief = relief
        switch operation {
        case .boreLayout:
            guard let bore, distance == nil, (1...32).contains(bore.copies),
                  [bore.offset, bore.pitch, bore.pivot].allSatisfy({ p in
                      [p.x, p.y, p.z].allSatisfy { abs($0) <= 100_000 }
                  }) else { throw ModelInputError("Enter 1–32 positions and XYZ values within ±100,000 mm.", fields: .amount) }
            if bore.copies == 1 {
                guard bore.sweep == 0, bore.pivot == .zero, bore.pitch == .zero, simd_length(bore.offset) >= 0.001 else {
                    throw ModelInputError("Move a single bore by at least 0.001 mm without an array.", fields: .amount)
                }
            } else if bore.sweep == 0 {
                guard bore.pivot == .zero, simd_length(bore.pitch) >= 0.001 else {
                    throw ModelInputError("Enter a nonzero linear pitch, or use a circular sweep.", fields: .amount)
                }
            } else if !(1e-6...(2 * Double.pi)).contains(abs(bore.sweep)) || bore.pitch != .zero {
                throw ModelInputError("Use a circular sweep up to ±360° without a linear pitch.", fields: .amount)
            }
        case .diameter:
            guard let diameter, distance == nil, (0.001...100_000).contains(diameter) else {
                throw ModelInputError("Enter a diameter from 0.001 to 100,000 mm.", fields: .amount)
            }
        case .tilt:
            guard let tilt, distance == nil, (1e-6...(Double.pi / 3)).contains(abs(tilt.angle)),
                  abs(tilt.heading) <= 2 * .pi, abs(tilt.pivotOffset) <= 100_000 else {
                throw ModelInputError("Enter a nonzero tilt up to 60°, heading within ±360° and pivot offset within ±100,000 mm.", fields: .amount)
            }
        case .wrap:
            guard let relief, distance == nil else { throw SketchError.invalid("Wrap requires a relief and no face offset.") }
            try relief.validate()
        case .move:
            guard let distance, (0.001...100_000).contains(abs(distance)) else {
                throw ModelInputError("Enter a signed move of 0.001 to 100,000 mm.", fields: .amount)
            }
        case .ribs:
            guard let ribs, distance == nil, (1...64).contains(ribs.count),
                  [ribs.reach, ribs.rise, ribs.thickness].allSatisfy(ModelLimits.positiveLength.contains) else {
                throw ModelInputError("Use 1–64 ribs with positive reach, rise and thickness.", fields: .amount)
            }
        case .faceBlend, .curvatureBlend:
            guard let distance, [distance, secondSetback ?? distance].allSatisfy({
                VariableFilletParameters.radiusRange.contains($0) && VariableFilletParameters.radiusRange.contains($0 * (endScale ?? 1))
            }) else {
                throw ModelInputError("Enter a blend size from 0.001 to 100,000 mm.", fields: .amount)
            }
        case .heal, .remove, .fullRound:
            guard distance == nil else { throw ModelInputError("\(operation.title) takes no distance.", fields: .amount) }
        case .replace:
            guard abs(distance ?? 0) <= 100_000 else {
                throw ModelInputError("Enter a replacement offset within ±100,000 mm.", fields: .amount)
            }
        }
        self.operation = operation
        self.distance = distance
    }
    private static let allowedKeys: Set<String> = ["operation", "distance", "relief", "diameter", "tilt", "bore", "ribs", "secondSetback", "endScale"]
    public init(from decoder: Decoder) throws {
        let input = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(operation: input.get("operation"), distance: input.getPresent("distance"), relief: input.getPresent("relief"),
                      diameter: input.getPresent("diameter"), tilt: input.getPresent("tilt"), bore: input.getPresent("bore"), ribs: input.getPresent("ribs"),
                      secondSetback: input.getPresent("secondSetback"), endScale: input.getPresent("endScale"))
    }
}

public struct DraftParameters: Codable, Equatable, Sendable {
    public static let angleMagnitude = 1e-6...(Double.pi / 6)
    public static let partingDepthRange = ModelLimits.positiveLength
    /// Positive angles taper inward away from the fixed face or parting plane.
    public let angle: Double
    /// Distance inward from the selected face to the fixed section for a two-sided draft.
    public let partingDepth: Double?

    public init(angle: Double, partingDepth: Double? = nil) throws {
        if let partingDepth {
            try requireInRange(partingDepth, Self.partingDepthRange, "Enter a positive parting depth inside the body.", fields: .startOffset)
        }
        self.partingDepth = partingDepth
        try requireInRange(abs(angle), Self.angleMagnitude, "Enter a draft angle with a magnitude from 0.0000573° to 30°.", fields: .amount)
        self.angle = angle
    }
    private static let allowedKeys: Set<String> = ["angle", "partingDepth"]
    public init(from decoder: Decoder) throws {
        let input = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(angle: input.get("angle"), partingDepth: input.getPresent("partingDepth"))
    }
}

public struct SweepParameters: Codable, Equatable, Sendable {
    public static let pathCountRange = 1...16
    public static let wallThicknessRange = ModelLimits.positiveLength

    public enum SectionProfile: Equatable, Sendable {
        case circle(center: Point2, radius: Double)
        case rectangle(center: Point2, width: Double, height: Double)
        case roundedRectangle(center: Point2, width: Double, height: Double, radius: Double)
        case polygon(center: Point2, sides: Int, radius: Double)

        public var center: Point2 {
            switch self { case .circle(let c, _), .rectangle(let c, _, _), .roundedRectangle(let c, _, _, _), .polygon(let c, _, _): c }
        }
    }

    public enum WallPlacement: String, CaseIterable, Codable, Sendable {
        case inward, centered, outward

        public func outwardThickness(for wall: Double) -> Double {
            switch self {
            case .inward: 0
            case .centered: wall / 2
            case .outward: wall
            }
        }

        public func inwardThickness(for wall: Double) -> Double { wall - outwardThickness(for: wall) }
    }

    public let pathEntityIds: [CADID]
    public let wallThickness: Double?
    public let mode: ExtrudeParameters.Mode
    public let closesAtStation: Bool
    public let wallPlacement: WallPlacement

    public var outwardThickness: Double { wallPlacement.outwardThickness(for: wallThickness ?? 0) }
    public var inwardThickness: Double { wallPlacement.inwardThickness(for: wallThickness ?? 0) }

    public init(pathEntityIds: [CADID], wallThickness: Double? = nil, mode: ExtrudeParameters.Mode = .newBody,
                closesAtStation: Bool = false, wallPlacement: WallPlacement = .inward) throws {
        guard Self.pathCountRange.contains(pathEntityIds.count) else {
            throw ModelInputError("Select between 1 and 16 path segments.", fields: .path)
        }
        guard Set(pathEntityIds).count == pathEntityIds.count else {
            throw ModelInputError("Choose each sweep path segment only once.", fields: .path)
        }
        if closesAtStation, pathEntityIds.count < 2 {
            throw ModelInputError("Choose a connected loop of at least two segments to close Sweep at a distance station.",
                                  fields: .path)
        }
        guard wallThickness != nil || wallPlacement == .inward else {
            throw ModelInputError("Enter a wall thickness before choosing a wall side.", fields: .amount)
        }
        self.wallPlacement = wallPlacement
        if let wallThickness {
            try requireInRange(wallThickness, Self.wallThicknessRange, "Enter a wall thickness from 0.001 to 100,000 mm.", fields: .amount)
        }
        self.pathEntityIds = pathEntityIds; self.wallThickness = wallThickness; self.mode = mode; self.closesAtStation = closesAtStation
    }

    private static let allowedKeys: Set<String> = ["pathEntityIds", "wallThickness", "mode", "closesAtStation", "wallPlacement"]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(pathEntityIds: o.get("pathEntityIds"), wallThickness: o.getIfPresent("wallThickness"),
                      mode: o.get("mode", default: .newBody), closesAtStation: o.getIfPresent("closesAtStation", default: false),
                      wallPlacement: o.get("wallPlacement", default: .inward))
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(pathEntityIds, forKey: "pathEntityIds"); try o.encodeIfPresent(wallThickness, forKey: "wallThickness")
        try o.encodeIfNotDefault(mode, default: .newBody, forKey: "mode")
        try o.encodeIfNotDefault(wallPlacement, default: .inward, forKey: "wallPlacement")
        try o.encodeIfTrue(closesAtStation, forKey: "closesAtStation")
    }

    /// Identifies the section in sketch coordinates. Sweep validates its relationship to the path separately.
    public static func sectionProfile(in draft: SketchDraft) -> SectionProfile? {
        let profile = draft.entities.filter(\.contributesToProfile)
        if profile.count == 1, case let .circle(center, radius) = profile[0].curve {
            return .circle(center: center, radius: radius)
        }
        guard (3...16).contains(profile.count) else { return nil }
        let edges = profile.compactMap { entity -> (start: Point2, end: Point2)? in
            guard case .line(let start, let end) = entity.curve, entity.curve.isValid(in: draft.coordinateSpace) else {
                return nil
            }
            return (start, end)
        }
        func polygon() -> SectionProfile? {
            guard edges.count == profile.count else { return nil }
            var remaining = edges
            let first = remaining.removeLast()
            var corners = [first.start], current = first.end
            while !remaining.isEmpty {
                guard let index = remaining.firstIndex(where: { near(current, $0.start) || near(current, $0.end) }) else { return nil }
                corners.append(current)
                let next = remaining.remove(at: index)
                current = near(current, next.start) ? next.end : next.start
            }
            guard near(current, first.start) else { return nil }
            // Every other corner must lie strictly on the same side of
            // each edge. This rejects crossed stars as well as notches.
            var winding: Bool?
            for i in corners.indices {
                let next = (i + 1) % corners.count
                let v = corners[next] - corners[i]
                guard simd_length(v) >= 0.001 - 1e-9 else { return nil }
                let normal = simd_normalize(Point2(-v.y, v.x))
                for j in corners.indices where j != i && j != next {
                    let distance = simd_dot(normal, corners[j] - corners[i])
                    if winding == nil { winding = distance > 0 }
                    guard abs(distance) > SketchSolver.linearTolerance, winding == (distance > 0) else { return nil }
                }
            }
            let center = edges.reduce(Point2.zero) { $0 + ($1.start + $1.end) } / Double(2 * edges.count)
            let radius = corners.map { simd_distance(center, $0) }.max() ?? 0
            return .polygon(center: center, sides: edges.count, radius: radius)
        }
        if edges.count == profile.count && edges.count != 4 { return polygon() }
        guard profile.count == 4 || profile.count == 8,
              edges.count == 4, let longest = edges.max(by: {
            simd_length_squared($0.end - $0.start) < simd_length_squared($1.end - $1.start)
        }) else { return nil }
        let x: Point2
        if profile.count == 8 {
            let direction = longest.end - longest.start
            var angle = atan2(direction.y, direction.x).remainder(dividingBy: .pi / 2)
            if abs(abs(angle) - .pi / 4) <= 1e-12 { angle = .pi / 4 }
            x = Point2(cos(angle), sin(angle))
        } else {
            x = simd_normalize(longest.end - longest.start)
        }
        let y = Point2(-x.y, x.x)
        func project(_ point: Point2) -> Point2 { Point2(simd_dot(point, x), simd_dot(point, y)) }

        let projected = edges.map { (start: project($0.start), end: project($0.end)) }
        let vertices = projected.flatMap { [$0.start, $0.end] }
        let low = vertices.reduce(Point2(repeating: .infinity)) { simd_min($0, $1) }
        let high = vertices.reduce(Point2(repeating: -.infinity)) { simd_max($0, $1) }
        let size = high - low
        guard size.x >= 0.001, size.y >= 0.001 else { return nil }

        let corners = [low, Point2(high.x, low.y), high, Point2(low.x, high.y)]
        func near(_ a: Point2, _ b: Point2) -> Bool { simd_distance(a, b) <= SketchSolver.linearTolerance }
        func matches(_ a: Point2, _ b: Point2, _ endpoints: (start: Point2, end: Point2)) -> Bool {
            (near(a, endpoints.start) && near(b, endpoints.end)) || (near(a, endpoints.end) && near(b, endpoints.start))
        }
        let center = (low + high) / 2
        let midpoint = x * center.x + y * center.y
        if profile.count == 8 {
            let arcs = profile.compactMap { entity -> (center: Point2, radius: Double, start: Point2, end: Point2)? in
                let curve = entity.curve
                guard case .arc(let center, let radius, _, let sweep) = curve,
                      abs(abs(sweep) - .pi / 2) <= SketchSolver.angularTolerance,
                      curve.isValid(in: draft.coordinateSpace),
                      let start = curve.point(.start), let end = curve.point(.end) else { return nil }
                return (project(center), radius, project(start), project(end))
            }
            guard arcs.count == 4, let radius = arcs.map(\.radius).min(),
                  arcs.allSatisfy({ $0.radius - radius <= SketchSolver.linearTolerance }),
                  min(size.x, size.y) - 2 * radius >= 0.001 - 1e-9 else { return nil }
            let directions = [Point2(1, 0), Point2(0, 1), Point2(-1, 0), Point2(0, -1)]
            var lines: Set<Int> = []
            var rounds: Set<Int> = []
            for index in corners.indices {
                let next = (index + 1) % corners.count
                let start = corners[index] + directions[index] * radius
                let end = corners[next] - directions[index] * radius
                let arcEnd = corners[next] + directions[next] * radius
                let arcCenter = end + directions[next] * radius
                guard let line = projected.firstIndex(where: { matches(start, end, $0) }),
                      let round = arcs.firstIndex(where: { near($0.center, arcCenter) && matches(end, arcEnd, ($0.start, $0.end)) }),
                      lines.insert(line).inserted, rounds.insert(round).inserted else { return nil }
            }
            return .roundedRectangle(center: midpoint, width: size.x, height: size.y, radius: radius)
        }
        var sides: Set<Int> = []
        for edge in projected {
            guard let side = corners.indices.first(where: { index in
                let a = corners[index], b = corners[(index + 1) % corners.count]
                return matches(a, b, edge)
            }), sides.insert(side).inserted else { return polygon() }
        }
        return .rectangle(center: midpoint, width: size.x, height: size.y)
    }

    public static func isPathSegment(_ entity: SketchEntity) -> Bool { entity.contributesToProfile }

    private struct PathSegment {
        let id: CADID, start: Point2, end: Point2

        init?(_ entity: SketchEntity) {
            guard SweepParameters.isPathSegment(entity), let start = entity.curve.point(.start),
                  let end = entity.curve.point(.end) else { return nil }
            id = entity.id; self.start = start; self.end = end
        }

        func exit(from point: Point2) -> Point2? {
            let atStart = SweepParameters.pathPointsMeet(point, start), atEnd = SweepParameters.pathPointsMeet(point, end)
            return atStart != atEnd ? (atStart ? end : start) : nil
        }
    }

    private static func pathPointsMeet(_ a: Point2, _ b: Point2) -> Bool { simd_distance(a, b) <= SketchSolver.linearTolerance }

    private static func point(_ point: Point2, liesOnCircle curve: Curve) -> Bool {
        guard case .circle(let center, let radius) = curve else { return false }
        return abs(simd_distance(point, center) - radius) <= SketchSolver.linearTolerance
    }

    /// Tests whether a path returns to its selected starting point in the path sketch's coordinates.
    /// The geometry kernel independently checks tangent continuity and clearance.
    public static func pathIsClosed(in draft: SketchDraft, entities: [CADID], startingNear start: Point2) -> Bool {
        if entities.count == 1, let id = entities.first,
           let entity = draft.entities.first(where: { $0.id == id && isPathSegment($0) }) {
            return point(start, liesOnCircle: entity.curve)
        }
        let selected = Set(entities)
        guard entities.count >= 2, pathCountRange.contains(entities.count), selected.count == entities.count else { return false }
        let segments = draft.entities.compactMap { selected.contains($0.id) ? PathSegment($0) : nil }
        guard segments.count == selected.count, Set(segments.map(\.id)).count == selected.count else { return false }
        let byID = Dictionary(uniqueKeysWithValues: segments.map { ($0.id, $0) })
        guard let firstID = entities.first, let first = byID[firstID], let firstExit = first.exit(from: start) else { return false }
        let entry = pathPointsMeet(start, first.start) ? first.start : first.end
        var exit = firstExit
        for id in entities.dropFirst() {
            guard !pathPointsMeet(exit, entry), let next = byID[id]?.exit(from: exit) else { return false }
            exit = next
        }
        return pathPointsMeet(exit, entry)
    }

    /// Follow the unbranched route from an open endpoint or around a closed loop in the path sketch's coordinates.
    /// Preview still verifies that the sections and path meet the kernel's geometric requirements.
    public static func connectedPath(in draft: SketchDraft, startingAt first: CADID, near start: Point2) throws -> [CADID] {
        func fail(_ message: String) -> ModelInputError { .init(message, fields: .path) }
        if let entity = draft.entities.first(where: { $0.id == first && isPathSegment($0) }), case .circle = entity.curve {
            guard point(start, liesOnCircle: entity.curve) else { throw fail("Center the section on the path circle.") }
            return [first]
        }
        let segments = draft.entities.compactMap(PathSegment.init)
        func neighbors(at point: Point2, excluding id: CADID) -> [(id: CADID, next: Point2)] {
            segments.flatMap { segment -> [(id: CADID, next: Point2)] in
                guard segment.id != id else { return [] }
                return (pathPointsMeet(point, segment.start) ? [(segment.id, segment.end)] : [])
                    + (pathPointsMeet(point, segment.end) ? [(segment.id, segment.start)] : [])
            }
        }
        let branch = fail("The connected path branches. Use one segment or remove the branch in the path sketch.")
        let invalidStart = fail("Start at an open endpoint or follow a complete closed loop.")
        guard let segment = segments.first(where: { $0.id == first }) else {
            throw fail("Select a line, arc, spline, or circle to start the sweep path.")
        }
        guard let firstExit = segment.exit(from: start) else {
            throw fail("Center the section at one endpoint of the first path segment.")
        }
        var route = [first], current = first, exit = firstExit
        let entry = pathPointsMeet(start, segment.start) ? segment.start : segment.end
        let predecessors = neighbors(at: entry, excluding: first)
        guard predecessors.count <= 1 else { throw branch }
        let predecessor = predecessors.first?.id
        while true {
            let matches = neighbors(at: exit, excluding: current)
            guard matches.count <= 1 else { throw branch }
            if pathPointsMeet(exit, entry) {
                guard current == predecessor, matches.first?.id == first else { throw invalidStart }
                return route
            }
            guard let match = matches.first else {
                guard predecessor == nil else { throw invalidStart }
                return route
            }
            guard !route.contains(match.id) else { throw invalidStart }
            guard route.count < pathCountRange.upperBound else { throw fail("A sweep path can contain up to 16 segments.") }
            route.append(match.id); current = match.id; exit = match.next
        }
    }
}

public struct HoleParameters: Codable, Equatable, Sendable {
    private static let entranceDepthRange = ModelLimits.positiveLength
    public static let drillPointAngleRange = ModelLimits.openStraightAngle
    public static let sketchCenterCount = 1...100
    public static let targetCount = 2...64
    public static let sketchTargetCount = 1...64

    public enum PlacementOrigin: String, CaseIterable, Codable, Sendable { case authoredFrame, faceCentroid }
    public enum SketchDirection: String, CaseIterable, Codable, Sendable { case normal, reverse }
    public enum Depth: Equatable, Sendable { case blind(Double), throughAll, toFace }
    public enum Entrance: Equatable, Sendable {
        case standard
        case counterbore(diameter: Double, depth: Double)
        case countersink(diameter: Double, angle: Double)
    }

    public struct PitchCircle: Codable, Equatable, Sendable {
        public static let diameterRange = ModelLimits.positiveDiameter
        public static let seedAngleRange = ModelLimits.signedFullTurn

        public let diameter: Double
        /// Angle in radians from local +X toward +Y.
        public let seedAngle: Double

        public init(diameter: Double, seedAngle: Double) throws {
            self.diameter = try requireInRange(diameter, Self.diameterRange, "Enter a pitch diameter from 0.002 to 100,000 mm.", fields: .pitchDiameter)
            self.seedAngle = try requireInRange(seedAngle, Self.seedAngleRange, "Enter a seed angle from −360° to 360°.", fields: .seedAngle)
        }

        private static let allowedKeys: Set<String> = ["diameter", "seedAngle"]

        public init(from decoder: Decoder) throws {
            let object = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(diameter: object.get("diameter"), seedAngle: object.get("seedAngle"))
        }

        public func center(around orbitCenter: Point2) -> Point2 {
            orbitCenter + (diameter / 2) * Point2(cos(seedAngle), sin(seedAngle))
        }
    }

    public let frame: SketchFrame
    public let center: Point2
    public let diameter: Double
    public let preset: HolePreset?
    public let depth: Depth
    /// Signed perpendicular distance from the To Face support. Positive values stop short of the face.
    public let endOffset: Double?
    public let entrance: Entrance
    public let pattern: CutPattern?
    public let pitchCircle: PitchCircle?
    public let placementOrigin: PlacementOrigin
    /// Suppressed copies, including addresses temporarily outside the current pattern counts.
    public let omittedPositions: Set<HolePatternPosition>
    /// Included angle in radians for a conical drill point below the cylindrical blind depth.
    public let drillPointAngle: Double?
    /// Circle and arc identities from the feature's layout sketch, in selection order.
    public let sketchCenters: [CADID]?
    public let multipleTargets: Bool
    public let sketchDirection: SketchDirection?
    // Original Hole records used the support plane without its boundary.
    public private(set) var requiresCenterOnFace = true

    public init(frame: SketchFrame, pitchCircle: PitchCircle, diameter: Double, depth: Depth,
                entrance: Entrance = .standard, circularPattern: CircularCutPattern,
                placementOrigin: PlacementOrigin = .authoredFrame,
                omittedPositions: Set<HolePatternPosition> = [], drillPointAngle: Double? = nil,
                endOffset: Double? = nil, preset: HolePreset? = nil, multipleTargets: Bool = false) throws {
        try self.init(frame: frame, center: circularPattern.center, diameter: diameter, depth: depth,
                      entrance: entrance, pattern: .circular(circularPattern), pitchCircle: pitchCircle,
                      placementOrigin: placementOrigin, omittedPositions: omittedPositions, drillPointAngle: drillPointAngle,
                      endOffset: endOffset, preset: preset, multipleTargets: multipleTargets)
    }

    /// With a pitch circle, the seed center is derived from the circular pattern's orbit center.
    public init(frame: SketchFrame, center: Point2, diameter: Double, depth: Depth,
                entrance: Entrance = .standard, pattern: CutPattern? = nil, pitchCircle: PitchCircle? = nil,
                placementOrigin: PlacementOrigin = .authoredFrame,
                omittedPositions: Set<HolePatternPosition> = [], drillPointAngle: Double? = nil,
                sketchCenters: [CADID]? = nil, endOffset: Double? = nil, preset: HolePreset? = nil,
                multipleTargets: Bool = false, sketchDirection: SketchDirection? = nil) throws {
        if sketchDirection != nil {
            guard sketchCenters != nil else {
                throw ModelInputError("Choose points, circle centers, or arc centers from the layout sketch.", fields: .profile)
            }
            guard depth != .toFace else {
                throw ModelInputError("Use Blind or Through All when drilling from a sketch plane.", fields: .endFace)
            }
        }
        if multipleTargets, depth == .toFace {
            throw ModelInputError("Use Blind or Through All for a hole across multiple bodies.", fields: .target)
        }
        if let sketchCenters {
            guard Self.sketchCenterCount.contains(sketchCenters.count), Set(sketchCenters).count == sketchCenters.count else {
                throw ModelInputError("Choose 1 to 100 distinct sketch centers.", fields: .profile)
            }
            guard center == .zero, placementOrigin == .authoredFrame, pattern == nil, pitchCircle == nil,
                  omittedPositions.isEmpty else {
                throw ModelInputError("Sketch centers define all hole positions.", fields: .profile)
            }
        }
        let limit = SketchCoordinateSpace.planarFace.coordinateLimit, label = Int(limit).formatted()
        let seedCenter: Point2
        if let pitchCircle {
            guard case .circular(let orbit) = pattern else {
                throw ModelInputError("Pitch diameter and seed angle require a circular hole pattern.", fields: .pitchDiameter, .seedAngle)
            }
            seedCenter = pitchCircle.center(around: orbit.center)
            guard abs(seedCenter.x) <= limit, abs(seedCenter.y) <= limit else {
                throw ModelInputError("Adjust the pitch circle so the seed center stays within ±\(label) mm.",
                                      fields: .pitchDiameter, .seedAngle)
            }
        } else {
            guard abs(center.x) <= limit else { throw ModelInputError("Enter a hole center X within ±\(label) mm.", fields: .centerX) }
            guard abs(center.y) <= limit else { throw ModelInputError("Enter a hole center Y within ±\(label) mm.", fields: .centerY) }
            seedCenter = center
        }
        try requireInRange(diameter, ModelLimits.positiveDiameter, "Enter a shaft diameter from 0.002 to 100,000 mm.", fields: .diameter)
        if let preset, diameter != preset.diameter {
            throw ModelInputError("Choose the preset diameter or switch to a custom diameter.", fields: .diameter)
        }
        if let required = preset?.socketHeadEntrance, entrance != required {
            throw ModelInputError("Use the socket head preset’s counterbore diameter and depth or choose a custom hole.",
                                  fields: .entranceDiameter, .entranceDepth)
        }
        guard omittedPositions.allSatisfy({ $0.canOmit(in: pattern) }) else {
            throw SketchError.invalid("Omitted positions must identify copies in the hole's pattern type.")
        }
        if let endOffset {
            guard depth == .toFace else { throw ModelInputError("End Offset requires To Face.", fields: .endOffset) }
            try ModelLimits.validateEndOffset(endOffset)
        }
        self.frame = frame; self.center = seedCenter; self.diameter = diameter; self.preset = preset; self.depth = depth
        self.endOffset = endOffset
        self.entrance = entrance; self.pattern = pattern; self.pitchCircle = pitchCircle
        self.placementOrigin = placementOrigin; self.omittedPositions = omittedPositions
        self.drillPointAngle = drillPointAngle; self.sketchCenters = sketchCenters
        self.multipleTargets = multipleTargets; self.sketchDirection = sketchDirection
        requiresCenterOnFace = sketchDirection == nil
        if case .countersink(_, let angle) = entrance, !(angle > 0 && angle < .pi) {
            throw ModelInputError("Enter a countersink included angle greater than 0° and less than 180°.", fields: .entranceAngle)
        }
        let seat = self.seat
        if let seat {
            guard Self.acceptsEntranceDiameter(seat.diameter, forShaft: diameter) else {
                throw ModelInputError("The entrance diameter must be at most 100,000 mm and exceed the shaft diameter by at least 0.002 mm.",
                                      fields: .entranceDiameter)
            }
            guard Self.entranceDepthRange.contains(seat.depth) else {
                if case .countersink = entrance {
                    throw ModelInputError("Adjust the included angle or entrance diameter so the countersink is 0.001 to 100,000 mm deep.",
                                          fields: .entranceAngle, .entranceDiameter)
                }
                throw ModelInputError("Enter a counterbore depth from 0.001 to 100,000 mm.", fields: .entranceDepth)
            }
        }
        if case .blind(let blindDepth) = depth {
            try requireInRange(blindDepth, ModelLimits.positiveLength, "Enter a blind depth from 0.001 to 100,000 mm.", fields: .blindDepth)
            if let seat {
                let minimum = seat.depth + Self.entranceDepthRange.lowerBound
                guard blindDepth + seat.roundoff + minimum.ulp >= minimum else {
                    throw ModelInputError("The blind depth must extend at least 0.001 mm past the entrance.", fields: .blindDepth)
                }
            }
        }
        if let drillPointAngle {
            guard case .blind(let blindDepth) = depth else {
                throw ModelInputError("A drill point requires a blind hole.", fields: .drillPointAngle)
            }
            try requireInRange(drillPointAngle, Self.drillPointAngleRange,
                               "Enter a drill point included angle greater than 0° and less than 180°.", fields: .drillPointAngle)
            let pointDepth = Self.drillPointDepth(diameter: diameter, angle: drillPointAngle)
            guard pointDepth >= 0.001 else {
                throw ModelInputError("Adjust the drill point angle so the point is at least 0.001 mm deep.", fields: .drillPointAngle)
            }
            guard blindDepth + pointDepth <= 100_000 else {
                throw ModelInputError("Adjust the cylindrical depth or drill point angle so the total depth is at most 100,000 mm.",
                                      fields: .blindDepth, .drillPointAngle)
            }
        }
    }

    /// Axial depth of the drill point for a shaft diameter and included angle in radians.
    public static func drillPointDepth(diameter: Double, angle: Double) -> Double { diameter / 2 / tan(angle / 2) }
    public var drillPointDepth: Double? { drillPointAngle.map { Self.drillPointDepth(diameter: diameter, angle: $0) } }

    public var totalBlindDepth: Double? {
        guard case .blind(let depth) = depth else { return nil }
        return depth + (drillPointDepth ?? 0)
    }

    public static func acceptsEntranceDiameter(_ entrance: Double, forShaft shaft: Double) -> Bool {
        entrance.isFinite && shaft.isFinite && entrance <= 100_000
            && (entrance - shaft) + (entrance.ulp + shaft.ulp) / 2 >= 0.002
    }

    public static func sketchCenter(in curve: Curve) -> Point2? {
        switch curve {
        case .point(let center), .circle(let center, _), .arc(let center, _, _, _): center
        case .line, .spline: nil
        }
    }

    public static func canProjectSketchCenters(from sketch: SketchFrame, onto face: SketchFrame) -> Bool {
        simd_length(simd_cross(sketch.normal, face.normal)) <= SketchSolver.angularTolerance
    }

    public static func projectSketchCenter(_ center: Point2, from sketch: SketchFrame, onto face: SketchFrame) -> SIMD3<Double> {
        let point = sketch.world(center)
        return point - simd_dot(point - face.origin, face.normal) * face.normal
    }

    var coincidentCircularPattern: CircularCutPattern? {
        guard case .circular(let circle)? = pattern, circle.center == center else { return nil }
        return circle
    }

    /// Axial depth from the entry face or layout plane, including any gap before the stock.
    public var seatDepth: Double? { seat?.depth }

    var seat: (diameter: Double, depth: Double, roundoff: Double)? {
        switch entrance {
        case .standard: return nil
        case .counterbore(let diameter, let depth): return (diameter, depth, 0)
        case .countersink(let outerDiameter, let angle):
            let divisor = 2 * tan(angle / 2), depth = (outerDiameter - diameter) / divisor
            guard depth.isFinite, divisor > 0 else { return (outerDiameter, depth, 0) }
            // Subtracting two authored diameters magnifies their rounding in a shallow seat.
            let roundoff = (outerDiameter.ulp + diameter.ulp) / (2 * divisor) + 4 * depth.ulp
            let range = Self.entranceDepthRange
            let nearestLimit = min(max(depth, range.lowerBound), range.upperBound)
            let supportedDepth = abs(depth - nearestLimit) <= roundoff ? nearestLimit : depth
            return (outerDiameter, supportedDepth, roundoff)
        }
    }

    public func preservingLegacyPlacement(from previous: HoleParameters?) -> HoleParameters {
        guard !multipleTargets, sketchCenters == nil, placementOrigin == .authoredFrame, pitchCircle == nil,
              let previous, !previous.requiresCenterOnFace,
              frame == previous.frame, center == previous.center else { return self }
        var result = self
        result.requiresCenterOnFace = false
        return result
    }

    private enum DepthKind: String, Codable { case blind, throughAll, toFace }
    private enum EntranceKind: String, Codable { case standard, counterbore, countersink }

    private static let baseKeys: Set<String> = [
        "frame", "center", "diameter", "preset", "depthKind", "entrance", "pattern",
        "centerOnFace", "pitchCircle", "placementOrigin", "omittedPositions", "sketchCenters", "multipleTargets", "sketchDirection"
    ]

    public init(from decoder: Decoder) throws {
        let o = try decoder.container(keyedBy: WireKey.self)
        let depthKind: DepthKind = try o.get("depthKind"), entranceKind: EntranceKind = try o.get("entrance")
        var keys = Self.baseKeys
        let depth: Depth
        switch depthKind {
        case .blind: keys.formUnion(["depth", "drillPointAngle"]); depth = .blind(try o.get("depth"))
        case .throughAll: depth = .throughAll
        case .toFace: keys.insert("endOffset"); depth = .toFace
        }
        let entrance: Entrance
        switch entranceKind {
        case .standard: entrance = .standard
        case .counterbore:
            keys.formUnion(["entranceDiameter", "entranceDepth"])
            entrance = .counterbore(diameter: try o.get("entranceDiameter"), depth: try o.get("entranceDepth"))
        case .countersink:
            keys.formUnion(["entranceDiameter", "entranceAngle"])
            entrance = .countersink(diameter: try o.get("entranceDiameter"), angle: try o.get("entranceAngle"))
        }
        try o.requireKeys(keys)
        let placementOrigin: PlacementOrigin = try o.get("placementOrigin", default: .authoredFrame)
        let omissions: [HolePatternPosition] = try o.get("omittedPositions", default: [])
        let omittedPositions = Set(omissions)
        guard omittedPositions.count == omissions.count else { throw SketchError.invalid("A hole pattern position can be omitted only once.") }
        try self.init(frame: o.get("frame"), center: o.get("center"), diameter: o.get("diameter"),
                      depth: depth, entrance: entrance, pattern: o.getIfPresent("pattern"),
                      pitchCircle: o.getIfPresent("pitchCircle"), placementOrigin: placementOrigin,
                      omittedPositions: omittedPositions, drillPointAngle: o.getPresent("drillPointAngle"),
                      sketchCenters: o.getPresent("sketchCenters"), endOffset: o.getPresent("endOffset"),
                      preset: o.getPresent("preset"), multipleTargets: o.get("multipleTargets", default: false),
                      sketchDirection: o.getPresent("sketchDirection"))
        let centerOnFace = try o.getIfPresent("centerOnFace", default: false)
        requiresCenterOnFace = sketchDirection == nil
            && (multipleTargets || sketchCenters != nil || placementOrigin == .faceCentroid || pitchCircle != nil || centerOnFace)
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(frame, forKey: "frame"); try o.encode(center, forKey: "center")
        try o.encodeIfNotDefault(placementOrigin, default: .authoredFrame, forKey: "placementOrigin")
        try o.encodeIfTrue(requiresCenterOnFace, forKey: "centerOnFace")
        try o.encode(diameter, forKey: "diameter"); try o.encodeIfPresent(preset, forKey: "preset")
        try o.encodeIfPresent(sketchDirection, forKey: "sketchDirection")
        try o.encodeIfTrue(multipleTargets, forKey: "multipleTargets")
        switch depth {
        case .blind(let value):
            try o.encode(DepthKind.blind, forKey: "depthKind"); try o.encode(value, forKey: "depth")
            try o.encodeIfPresent(drillPointAngle, forKey: "drillPointAngle")
        case .throughAll: try o.encode(DepthKind.throughAll, forKey: "depthKind")
        case .toFace: try o.encode(DepthKind.toFace, forKey: "depthKind"); try o.encodeIfPresent(endOffset, forKey: "endOffset")
        }
        switch entrance {
        case .standard: try o.encode(EntranceKind.standard, forKey: "entrance")
        case .counterbore(let diameter, let depth):
            try o.encode(EntranceKind.counterbore, forKey: "entrance")
            try o.encode(diameter, forKey: "entranceDiameter"); try o.encode(depth, forKey: "entranceDepth")
        case .countersink(let diameter, let angle):
            try o.encode(EntranceKind.countersink, forKey: "entrance")
            try o.encode(diameter, forKey: "entranceDiameter"); try o.encode(angle, forKey: "entranceAngle")
        }
        try o.encodeIfPresent(pattern, forKey: "pattern"); try o.encodeIfPresent(pitchCircle, forKey: "pitchCircle")
        try o.encodeIfPresent(sketchCenters, forKey: "sketchCenters")
        if !omittedPositions.isEmpty { try o.encode(omittedPositions.sorted { $0.archiveOrder < $1.archiveOrder }, forKey: "omittedPositions") }
    }
}

public struct ThreadParameters: Codable, Equatable, Sendable {
    public static let diameterRange = 1.0...200.0
    public static let pitchRange = 0.2...10.0
    /// Saved custom Threads use the original rim-to-depth geometry.
    public static let maximumTurns = 32.0
    public static let advancedMaximumTurns = 12.0
    public static let startOffsetRange = 0.0...100_000.0

    public enum Hand: String, CaseIterable, Codable, Hashable, Sendable { case right, left }

    public let nominalDiameter, pitch, length: Double
    public let size: HolePreset.Size?
    public let hand: Hand
    /// Nonnegative distance added after the built-in runout at the selected rim.
    /// An explicit zero uses the finite thread and lead-in; nil retains the original cut.
    public let startOffset: Double?

    public var usesAdvancedGeometry: Bool { startOffset != nil }
    public var catalogPilotDiameter: Double? { size.map { HolePreset(size: $0, kind: .tapDrill).diameter } }
    /// Axial location of the first helical center from the selected rim, including the native runout.
    public var firstHelicalCenterOffset: Double { startOffset.map { $0 + 0.55 * pitch } ?? 0 }

    public init(nominalDiameter: Double, pitch: Double, length: Double, size: HolePreset.Size? = nil,
                hand: Hand = .right, startOffset: Double? = nil) throws {
        guard startOffset != nil || (size == nil && hand == .right) else {
            throw ModelInputError("Enter a start offset for a catalog or left-hand thread.", fields: .threadStartOffset)
        }
        self.nominalDiameter = try requireInRange(nominalDiameter, Self.diameterRange,
                                                 "Enter a nominal diameter from 1 to 200 mm.", fields: .threadDiameter)
        self.pitch = try requireInRange(pitch, Self.pitchRange, "Enter a pitch from 0.2 to 10 mm.", fields: .threadPitch)
        if let size {
            guard nominalDiameter == size.nominalDiameter else {
                throw ModelInputError("The nominal diameter must match the selected thread size.", fields: .threadDiameter)
            }
            guard pitch == size.pitch else {
                throw ModelInputError("The pitch must match the selected thread size.", fields: .threadPitch)
            }
        }
        if let startOffset {
            try requireInRange(startOffset, Self.startOffsetRange, "Enter a start offset from 0 to 100,000 mm.", fields: .threadStartOffset)
            // An explicit unit conversion can round an exact whole number of pitches by one ULP.
            let maximum = Self.advancedMaximumTurns * pitch
            try requireInRange(length, pitch.nextDown...maximum.nextUp,
                               "Enter a threaded length from one to 12 pitches.", fields: .threadLength)
        } else {
            try requireInRange(length, pitch...(Self.maximumTurns * pitch),
                               "Enter a threaded length from one to 32 pitches.", fields: .threadLength)
        }
        self.length = length
        self.size = size
        self.hand = hand
        self.startOffset = startOffset
    }

    public init(size: HolePreset.Size, length: Double, hand: Hand = .right, startOffset: Double = 0) throws {
        try self.init(nominalDiameter: size.nominalDiameter, pitch: size.pitch, length: length, size: size,
                      hand: hand, startOffset: startOffset)
    }

    private static let allowedKeys: Set<String> = ["nominalDiameter", "pitch", "length", "size", "hand", "startOffset"]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(nominalDiameter: o.get("nominalDiameter"), pitch: o.get("pitch"), length: o.get("length"),
                      size: o.getPresent("size"), hand: o.get("hand", default: .right), startOffset: o.getPresent("startOffset"))
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(nominalDiameter, forKey: "nominalDiameter"); try o.encode(pitch, forKey: "pitch"); try o.encode(length, forKey: "length")
        try o.encodeIfPresent(size, forKey: "size")
        if usesAdvancedGeometry { try o.encode(hand, forKey: "hand") }
        try o.encodeIfPresent(startOffset, forKey: "startOffset")
    }
}

public struct ExtrudeParameters: Codable, Equatable, Sendable {
    public static let startOffsetRange = ModelLimits.signedOffset
    public static let endOffsetRange = ModelLimits.signedOffset
    public static let draftAngleRange = (-Double.pi / 6)...(Double.pi / 6)
    public static let multipleTargetCount = Feature.profileCutTargetCount

    public enum Direction: String, CaseIterable, Codable, Sendable {
        case normal, reverse, symmetric, twoSides

        public func supports(_ extent: Extent) -> Bool {
            switch self {
            case .normal, .reverse: true
            case .symmetric: extent != .toFace
            case .twoSides: extent == .distance
            }
        }

        public var supportsDraftAngle: Bool { self == .normal || self == .reverse }

        public func title(for extent: Extent) -> String {
            switch self {
            case .twoSides: "Two Sides"
            case .symmetric where extent == .throughAll: "Both Directions"
            default: rawValue.capitalized
            }
        }
    }
    public enum Mode: String, CaseIterable, Codable, Sendable {
        case newBody, join, cut
        public var title: String { self == .newBody ? "New Body" : rawValue.capitalized }
    }
    public enum Extent: String, CaseIterable, Codable, Sendable {
        case distance, throughAll, toFace
        public var title: String {
            switch self { case .distance: "Fixed Depth"; case .throughAll: "Through All"; case .toFace: "To Face" }
        }
    }

    public var distance: Double
    public var direction: Direction
    public var mode: Mode
    public var extent: Extent
    public var pattern: CutPattern?
    public var thinWallThickness, startOffset, reverseDistance, draftAngle, endOffset: Double?
    public var thinWallPlacement: ThinWallPlacement
    /// Authored curve direction used to orient an open, one-sided wall.
    public var thinWallAnchor: CADID?
    public var profileCurveIDs: [CADID]?
    public var profileRegion: SketchRegionReference?
    /// Require the referenced trimmed face to cover the projected profile.
    public var requiresEndFaceCoverage: Bool
    /// An explicit ordered scope of profile targets. The first Join target owns the result.
    public var multipleTargets: Bool

    public init(distance: Double, direction: Direction = .normal, mode: Mode = .newBody,
                extent: Extent = .distance, pattern: CutPattern? = nil, thinWallThickness: Double? = nil,
                startOffset: Double? = nil, reverseDistance: Double? = nil, profileCurveIDs: [CADID]? = nil,
                draftAngle: Double? = nil, endOffset: Double? = nil, multipleTargets: Bool = false,
                profileRegion: SketchRegionReference? = nil, requiresEndFaceCoverage: Bool = false,
                thinWallPlacement: ThinWallPlacement = .centered, thinWallAnchor: CADID? = nil) {
        self.distance = distance; self.direction = direction; self.mode = mode; self.extent = extent
        self.pattern = pattern; self.thinWallThickness = thinWallThickness
        self.thinWallPlacement = thinWallPlacement
        self.thinWallAnchor = thinWallAnchor
        self.startOffset = startOffset; self.reverseDistance = reverseDistance; self.profileCurveIDs = profileCurveIDs
        self.draftAngle = draftAngle; self.endOffset = endOffset; self.multipleTargets = multipleTargets
        self.profileRegion = profileRegion
        self.requiresEndFaceCoverage = requiresEndFaceCoverage
    }

    func validate() throws {
        guard !multipleTargets || (mode != .newBody && extent != .toFace) else {
            throw ModelInputError("Multiple targets require Fixed Depth Join or Fixed Depth or Through All Cut.", fields: .target)
        }
        guard ModelLimits.positiveLength.contains(distance) else { throw SketchError.invalid("Invalid extrusion distance.") }
        guard mode == .cut || extent != .throughAll else { throw SketchError.invalid("Through All requires a cut.") }
        guard mode != .newBody || pattern == nil else { throw SketchError.invalid("Extrusion patterns require Join or Cut.") }
        guard direction != .twoSides || extent == .distance else {
            throw ModelInputError("Two Sides requires Fixed Depth.", fields: .reverseDistance)
        }
        guard direction.supports(extent) else {
            throw SketchError.invalid("To Face requires the Normal or Reverse direction.")
        }
        if direction == .twoSides {
            guard let reverseDistance else { throw ModelInputError("Two Sides requires a separate reverse depth.", fields: .reverseDistance) }
            try Self.validateTwoSides(forward: distance, reverse: reverseDistance)
        } else if reverseDistance != nil {
            throw ModelInputError("Choose Two Sides to set a separate reverse depth.", fields: .reverseDistance)
        }
        try Self.validateThinWall(thinWallThickness, placement: thinWallPlacement, anchor: thinWallAnchor)
        if let startOffset { try Self.validateStartOffset(startOffset) }
        if let endOffset {
            guard extent == .toFace else { throw ModelInputError("End Offset requires To Face.", fields: .endOffset) }
            try Self.validateEndOffset(endOffset)
        }
        guard !requiresEndFaceCoverage || extent == .toFace else {
            throw ModelInputError("Require Face Coverage applies to To Face only.", fields: .support)
        }
        if let draftAngle {
            guard extent == .distance, direction.supportsDraftAngle, thinWallThickness == nil else {
                throw ModelInputError("Draft Angle requires a Fixed Depth solid profile in the Normal or Reverse direction.", fields: .extrudeDraftAngle)
            }
            try Self.validateDraftAngle(draftAngle)
        }
        if profileRegion != nil, thinWallThickness != nil || profileCurveIDs != nil {
            throw ModelInputError("Choose one solid region, or change Profile Geometry to use contours or a thin-wall path.", fields: .profile)
        }
        if let profileCurveIDs {
            guard thinWallThickness == nil else { throw ModelInputError("Use Solid Profile to select individual contours.", fields: .profile) }
            guard !profileCurveIDs.isEmpty, Set(profileCurveIDs).count == profileCurveIDs.count else {
                throw ModelInputError("Select at least one contour and include each curve once.", fields: .profile)
            }
        }
    }

    static func validateThinWall(_ thickness: Double?, placement: ThinWallPlacement, anchor: CADID?) throws {
        if let thickness { try validateThinWallThickness(thickness) }
        guard thickness != nil || placement == .centered else {
            throw ModelInputError("Choose Thin Wall before setting a wall side.", fields: .thinWallThickness)
        }
        guard (placement == .left || placement == .right) == (anchor != nil) else {
            throw ModelInputError("Left and Right require one direction reference on the open path.", fields: .profile)
        }
    }

    static func validateThinWallThickness(_ thickness: Double) throws {
        try requireInRange(thickness, SketchDraft.thinWallThicknessRange, "Enter a wall thickness from 0.002 to 100,000 mm.", fields: .thinWallThickness)
    }

    public static func validateStartOffset(_ offset: Double) throws {
        try requireInRange(offset, startOffsetRange, "Enter a start offset from −100,000 to 100,000 mm.", fields: .startOffset)
    }

    public static func validateEndOffset(_ offset: Double) throws {
        try ModelLimits.validateEndOffset(offset)
    }

    public static func validateDraftAngle(_ angle: Double) throws {
        try requireInRange(angle, draftAngleRange, "Enter a draft angle from −30° to 30°.", fields: .extrudeDraftAngle)
    }

    public static func validateTwoSides(forward: Double, reverse: Double) throws {
        try requireInRange(forward, ModelLimits.positiveLength, "Enter a forward depth from 0.001 to 100,000 mm.", fields: .amount)
        try requireInRange(reverse, ModelLimits.positiveLength, "Enter a reverse depth from 0.001 to 100,000 mm.", fields: .reverseDistance)
        guard forward + reverse <= ModelLimits.positiveLength.upperBound else {
            throw ModelInputError("Forward and reverse depths must total at most 100,000 mm.", fields: .reverseDistance, .amount)
        }
    }

    public static func startFrame(from sketch: SketchFrame, offset: Double?) throws -> SketchFrame {
        guard let offset else { return sketch }
        try validateStartOffset(offset)
        let frame = sketch.offsetAlongNormal(by: offset)
        guard SketchFrame.validOrigin(frame.origin) else {
            throw ModelInputError("The extrusion start plane is outside the supported coordinate range.", fields: .startOffset)
        }
        return frame
    }

    private static let allowedKeys: Set<String> = [
        "distance", "direction", "mode", "extent", "pattern",
        "thinWallThickness", "startOffset", "reverseDistance", "profileCurveIDs", "draftAngle",
        "endOffset", "multipleTargets", "profileRegion", "requiresEndFaceCoverage", "thinWallPlacement", "thinWallAnchor"
    ]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        self.init(distance: try o.get("distance"), direction: try o.get("direction"), mode: try o.get("mode"),
                  extent: try o.getIfPresent("extent", default: .distance), pattern: try o.getIfPresent("pattern"),
                  thinWallThickness: try o.getPresent("thinWallThickness"), startOffset: try o.getPresent("startOffset"),
                  reverseDistance: try o.getPresent("reverseDistance"), profileCurveIDs: try o.getPresent("profileCurveIDs"),
                  draftAngle: try o.getPresent("draftAngle"), endOffset: try o.getPresent("endOffset"),
                  multipleTargets: try o.get("multipleTargets", default: false), profileRegion: try o.getPresent("profileRegion"),
                  requiresEndFaceCoverage: try o.get("requiresEndFaceCoverage", default: false),
                  thinWallPlacement: try o.get("thinWallPlacement", default: .centered), thinWallAnchor: try o.getPresent("thinWallAnchor"))
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(distance, forKey: "distance"); try o.encode(direction, forKey: "direction"); try o.encode(mode, forKey: "mode")
        try o.encodeIfNotDefault(extent, default: .distance, forKey: "extent")
        try o.encodeIfPresent(pattern, forKey: "pattern"); try o.encodeIfPresent(thinWallThickness, forKey: "thinWallThickness")
        try o.encodeIfNotDefault(thinWallPlacement, default: .centered, forKey: "thinWallPlacement")
        try o.encodeIfPresent(thinWallAnchor, forKey: "thinWallAnchor"); try o.encodeIfPresent(startOffset, forKey: "startOffset")
        try o.encodeIfPresent(reverseDistance, forKey: "reverseDistance"); try o.encodeIfPresent(profileCurveIDs, forKey: "profileCurveIDs")
        try o.encodeIfPresent(profileRegion, forKey: "profileRegion"); try o.encodeIfPresent(draftAngle, forKey: "draftAngle")
        try o.encodeIfPresent(endOffset, forKey: "endOffset")
        try o.encodeIfTrue(requiresEndFaceCoverage, forKey: "requiresEndFaceCoverage")
        try o.encodeIfTrue(multipleTargets, forKey: "multipleTargets")
    }

    func sweepRange(frame: SketchFrame, target: SolidProperties?) -> (start: Double, distance: Double) {
        sweepRange(frame: frame, targets: target.map { [$0] } ?? [])
    }

    func sweepRange(frame: SketchFrame, targets: [SolidProperties]) -> (start: Double, distance: Double) {
        guard extent == .throughAll, !targets.isEmpty else {
            if direction == .twoSides, let reverseDistance { return (-reverseDistance, distance + reverseDistance) }
            let start = direction == .symmetric ? -distance / 2 : 0
            return (start, direction == .reverse ? -distance : distance)
        }

        // Project the target's world bounds onto the start plane normal. Using bounds
        // can extend the temporary tool past the stock, but never short of it.
        let normal = frame.normal
        let clearance = 0.01
        var low = -clearance, high = clearance
        for target in targets {
            let center = (target.minimum + target.maximum) / 2
            let halfSize = (target.maximum - target.minimum) / 2
            let projectedCenter = simd_dot(center - frame.origin, normal)
            let projectedHalfSize = simd_dot(halfSize, simd_abs(normal))
            low = min(low, projectedCenter - projectedHalfSize - clearance)
            high = max(high, projectedCenter + projectedHalfSize + clearance)
        }
        switch direction {
        case .normal: return (0, high)
        case .reverse: return (0, low)
        case .symmetric, .twoSides: return (low, high - low)
        }
    }
}

public struct RevolveParameters: Codable, Equatable, Sendable {
    public enum Axis: Hashable, Sendable { case constructionLine(CADID), sketchX, sketchY, referenceEdge }

    public var angle: Double
    /// Center the total signed sweep on the sketch plane.
    public var symmetric: Bool
    /// Magnitude swept opposite the signed forward angle in Two Sides mode.
    public var reverseAngle: Double?
    public var mode: ExtrudeParameters.Mode
    public var axis: Axis
    public var profileCurveIDs: [CADID]?
    public var profileRegion: SketchRegionReference?
    /// Total wall thickness measured normal to the solved path before revolution.
    public var thinWallThickness: Double?
    public var thinWallPlacement: ThinWallPlacement
    /// Authored curve direction used to orient an open, one-sided wall.
    public var thinWallAnchor: CADID?
    public var pattern: CutPattern?
    public var multipleTargets: Bool

    public var axisEntityId: CADID? {
        if case .constructionLine(let id) = axis { id } else { nil }
    }

    public init(angle: Double, mode: ExtrudeParameters.Mode = .newBody, axisEntityId: CADID,
                profileCurveIDs: [CADID]? = nil, pattern: CutPattern? = nil, multipleTargets: Bool = false,
                profileRegion: SketchRegionReference? = nil, thinWallThickness: Double? = nil,
                thinWallPlacement: ThinWallPlacement = .centered, thinWallAnchor: CADID? = nil, symmetric: Bool = false,
                reverseAngle: Double? = nil) {
        self.init(angle: angle, mode: mode, axis: .constructionLine(axisEntityId),
                  profileCurveIDs: profileCurveIDs, pattern: pattern, multipleTargets: multipleTargets,
                  profileRegion: profileRegion, thinWallThickness: thinWallThickness,
                  thinWallPlacement: thinWallPlacement, thinWallAnchor: thinWallAnchor, symmetric: symmetric,
                  reverseAngle: reverseAngle)
    }

    public init(angle: Double, mode: ExtrudeParameters.Mode = .newBody, axis: Axis,
                profileCurveIDs: [CADID]? = nil, pattern: CutPattern? = nil, multipleTargets: Bool = false,
                profileRegion: SketchRegionReference? = nil, thinWallThickness: Double? = nil,
                thinWallPlacement: ThinWallPlacement = .centered, thinWallAnchor: CADID? = nil, symmetric: Bool = false,
                reverseAngle: Double? = nil) {
        self.angle = angle; self.mode = mode; self.axis = axis; self.profileCurveIDs = profileCurveIDs; self.pattern = pattern
        self.multipleTargets = multipleTargets; self.profileRegion = profileRegion
        self.thinWallThickness = thinWallThickness
        self.thinWallPlacement = thinWallPlacement
        self.thinWallAnchor = thinWallAnchor
        self.symmetric = symmetric
        self.reverseAngle = reverseAngle
    }

    /// Directed angles from the sketch in radians. A complete turn keeps its seam on the sketch.
    public static func angularLimits(angle: Double, symmetric: Bool, reverseAngle: Double?) throws
        -> (start: Double, end: Double) {
        try requireInRange(abs(angle), ModelLimits.sweepAngle, "Enter a nonzero angle up to 360°.", fields: .amount)
        guard let reverseAngle else {
            return symmetric && abs(angle) != 2 * .pi ? (-angle / 2, angle / 2) : (0, angle)
        }
        guard !symmetric else {
            throw ModelInputError("Choose Two Sides to set a reverse angle.", fields: .reverseAngle)
        }
        try requireInRange(reverseAngle, ModelLimits.sweepAngle, "Enter a positive reverse angle.", fields: .reverseAngle)
        // Two angles converted independently from degrees can sum to a few ulps over 2π.
        let turn = 2 * Double.pi, total = abs(angle) + reverseAngle
        if abs(total - turn) <= 8 * turn.ulp { return (0, angle < 0 ? -turn : turn) }
        guard total < turn else {
            throw ModelInputError("The forward and reverse angles together must fit within 360°.", fields: .amount, .reverseAngle)
        }
        return (angle < 0 ? reverseAngle : -reverseAngle, angle)
    }

    /// Keep the sketch frame for pattern spacing, rotating only the swept section.
    func sweep(from frame: SketchFrame, about axis: (start: Point2, end: Point2)) throws
        -> (frame: SketchFrame, angle: Double) {
        let limits = try Self.angularLimits(angle: angle, symmetric: symmetric, reverseAngle: reverseAngle)
        let start = limits.start == 0 ? frame : try Self.rotatedFrame(frame, about: axis, by: limits.start)
        return (start, limits.end - limits.start)
    }

    /// Rotate a sketch frame about an in-plane axis by a signed angle in radians.
    public static func rotatedFrame(_ frame: SketchFrame, about axis: (start: Point2, end: Point2),
                                    by angle: Double) throws -> SketchFrame {
        guard angle.isFinite else { throw GeometryFailure(.invalidInput, "Enter a finite revolve angle.", fields: .amount) }
        let delta = axis.end - axis.start
        let direction = delta.x * frame.xDirection + delta.y * frame.yDirection
        let length = simd_length(direction)
        guard length.isFinite, length > 0 else {
            throw GeometryFailure(.invalidInput, "Choose a nonzero revolve axis.", fields: .axis)
        }
        let rotation = simd_quatd(angle: angle, axis: direction / length)
        let offset = axis.start.x * frame.xDirection + axis.start.y * frame.yDirection
        return SketchFrame(origin: frame.origin + (offset - rotation.act(offset)),
                           xDirection: rotation.act(frame.xDirection), yDirection: rotation.act(frame.yDirection))
    }

    /// Converts the directed world-space endpoints of a straight edge to the profile plane.
    public static func referenceAxis(start: SIMD3<Double>, end: SIMD3<Double>, in frame: SketchFrame) throws
        -> (start: Point2, end: Point2) {
        let first = start - frame.origin, last = end - frame.origin, direction = end - start, normal = frame.normal
        guard abs(simd_dot(first, normal)) <= SketchSolver.linearTolerance,
              abs(simd_dot(last, normal)) <= SketchSolver.linearTolerance,
              abs(simd_dot(direction, normal)) <= simd_length(direction) * sin(SketchSolver.angularTolerance) else {
            throw GeometryFailure(.reference, "Choose a straight edge lying in the profile sketch plane.", fields: .axis)
        }
        func local(_ offset: SIMD3<Double>) -> Point2 { Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection)) }
        let a = local(first), b = local(last), length = simd_distance(a, b)
        guard length.isFinite, length >= 0.001 else {
            throw GeometryFailure(.reference, "Choose a revolve axis edge at least 0.001 mm long.", fields: .axis)
        }
        return (a, b)
    }

    static func constructionAxis(_ id: CADID, in draft: SketchDraft) throws -> (start: Point2, end: Point2) {
        guard let entity = draft.entities.first(where: { $0.id == id }),
              entity.construction, case .line(let start, let end) = entity.curve else {
            throw GeometryFailure(.reference, "Select a straight construction line in the profile sketch.", fields: .axis)
        }
        return (start, end)
    }

    func validatePattern(in coordinateSpace: SketchCoordinateSpace = .planarFace) throws {
        guard mode != .newBody || pattern == nil else {
            throw ModelInputError("Revolve patterns require Join or Cut.", fields: .target)
        }
        if case .circular(let circle)? = pattern { try circle.validateCenter(in: coordinateSpace) }
    }

    func validate() throws {
        guard !multipleTargets || mode != .newBody else {
            throw ModelInputError("Multiple targets require Revolve Join or Cut.", fields: .target)
        }
        _ = try Self.angularLimits(angle: angle, symmetric: symmetric, reverseAngle: reverseAngle)
        try validatePattern()
        try ExtrudeParameters.validateThinWall(thinWallThickness, placement: thinWallPlacement, anchor: thinWallAnchor)
        if thinWallThickness != nil {
            guard profileCurveIDs == nil, profileRegion == nil else {
                throw ModelInputError("Use the whole sketch path for Thin Wall.", fields: .profile)
            }
        }
        if let profileRegion {
            guard profileCurveIDs == nil, !profileRegion.spans.contains(where: { $0.curve == axisEntityId }) else {
                throw ModelInputError("Choose one profile region distinct from the construction axis.", fields: .profile)
            }
        }
        if let profileCurveIDs {
            guard !profileCurveIDs.isEmpty, Set(profileCurveIDs).count == profileCurveIDs.count else {
                throw ModelInputError("Select at least one contour and include each curve once.", fields: .profile)
            }
            if let axisEntityId, profileCurveIDs.contains(axisEntityId) {
                throw ModelInputError("Choose the construction axis separately from the profile contours.", fields: .profile)
            }
        }
    }

    private static let allowedKeys: Set<String> = [
        "angle", "mode", "axisEntityId", "axis", "profileCurveIDs", "pattern", "multipleTargets",
        "profileRegion", "thinWallThickness", "thinWallPlacement", "thinWallAnchor", "symmetric", "reverseAngle"
    ]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        let axis: Axis
        if o.contains("axis") {
            guard !o.contains("axisEntityId") else { throw SketchError.invalid("A Revolve must have exactly one axis source.") }
            switch try o.get("axis") as String {
            case "sketchX": axis = .sketchX; case "sketchY": axis = .sketchY; case "referenceEdge": axis = .referenceEdge
            default: throw SketchError.invalid("Unknown Revolve axis source.")
            }
        } else { axis = .constructionLine(try o.get("axisEntityId")) }
        self.init(angle: try o.get("angle"), mode: try o.get("mode"), axis: axis,
                  profileCurveIDs: try o.getPresent("profileCurveIDs"), pattern: try o.getPresent("pattern"),
                  multipleTargets: try o.get("multipleTargets", default: false), profileRegion: try o.getPresent("profileRegion"),
                  thinWallThickness: try o.getPresent("thinWallThickness"),
                  thinWallPlacement: try o.get("thinWallPlacement", default: .centered),
                  thinWallAnchor: try o.getPresent("thinWallAnchor"), symmetric: try o.get("symmetric", default: false),
                  reverseAngle: try o.getPresent("reverseAngle"))
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(angle, forKey: "angle"); try o.encode(mode, forKey: "mode")
        try o.encodeIfTrue(symmetric, forKey: "symmetric"); try o.encodeIfPresent(reverseAngle, forKey: "reverseAngle")
        switch axis {
        case .constructionLine(let id): try o.encode(id, forKey: "axisEntityId")
        case .sketchX: try o.encode("sketchX", forKey: "axis")
        case .sketchY: try o.encode("sketchY", forKey: "axis")
        case .referenceEdge: try o.encode("referenceEdge", forKey: "axis")
        }
        try o.encodeIfPresent(profileCurveIDs, forKey: "profileCurveIDs"); try o.encodeIfPresent(profileRegion, forKey: "profileRegion")
        try o.encodeIfPresent(thinWallThickness, forKey: "thinWallThickness")
        try o.encodeIfNotDefault(thinWallPlacement, default: .centered, forKey: "thinWallPlacement")
        try o.encodeIfPresent(thinWallAnchor, forKey: "thinWallAnchor"); try o.encodeIfPresent(pattern, forKey: "pattern")
        try o.encodeIfTrue(multipleTargets, forKey: "multipleTargets")
    }
}

public enum BooleanOperation: String, CaseIterable, Codable, Sendable {
    case union, cut, intersect
    public var title: String { rawValue.capitalized }
}

/// The arms are ordered exactly like the three selected edge references.
public struct CornerFilletParameters: Sendable, Equatable {
    public struct Arm: Codable, Equatable, Sendable {
        public let radius: Double, setback: Double
        public init(radius: Double, setback: Double) {
            self.radius = radius
            self.setback = setback
        }
        public init(from decoder: Decoder) throws {
            let object = try decoder.wireContainer(requiring: ["radius", "setback"])
            try self.init(radius: object.get("radius"), setback: object.get("setback"))
        }
    }
    public let radius: Double, arms: [Arm]

    public init(radius: Double, arms: [Arm]) throws {
        self.radius = try requireInRange(radius, ModelLimits.positiveLength, "Choose a positive corner radius.", fields: .amount)
        guard arms.count == 3 else { throw ModelInputError("Give each of three edges a radius and setback.", fields: .edges) }
        for (i, arm) in arms.enumerated() {
            try requireInRange(arm.radius, ModelLimits.positiveLength, "Choose a positive radius.", fields: .cornerRadius(i))
            guard ModelLimits.positiveLength.contains(arm.setback), arm.setback > radius else {
                throw ModelInputError("Set the setback beyond the corner radius.", fields: .cornerSetback(i), .amount)
            }
        }
        self.arms = arms
    }
}

public struct VariableFilletParameters: Equatable, Sendable {
    public static let radiusRange = ModelLimits.positiveLength
    public static let percentRange = 1.0...99.0
    public static let maxStations = 8
    public struct Middle: Equatable, Sendable, Codable {
        public let radius: Double
        /// Percentage of the entire tangent contour, measured from the saved start vertex.
        public let percent: Double

        public init(radius: Double, percent: Double) {
            self.radius = radius
            self.percent = percent
        }

        private static let allowedKeys: Set<String> = ["radius", "percent"]

        public init(from decoder: Decoder) throws {
            let row = try decoder.container(keyedBy: WireKey.self)
            try row.requireKeys(Self.allowedKeys)
            self.init(radius: try row.get("radius"), percent: try row.get("percent"))
        }
    }
    public let startRadius: Double, endRadius: Double
    public let startVertexKey: String, endVertexKey: String
    public let stations: [Middle]
    public var middle: Middle? { stations.first }

    public init(startRadius: Double, endRadius: Double, startVertexKey: String, endVertexKey: String,
                middleRadius: Double? = nil, middlePercent: Double? = nil) throws {
        let stations: [Middle]
        switch (middleRadius, middlePercent) {
        case (nil, nil): stations = []
        case (let radius?, let percent?): stations = [Middle(radius: radius, percent: percent)]
        default: throw ModelInputError("Enter both the middle radius and its position.", fields: .filletMiddleRadius, .filletMiddlePercent)
        }
        try self.init(startRadius: startRadius, endRadius: endRadius, startVertexKey: startVertexKey,
                      endVertexKey: endVertexKey, stations: stations)
    }

    public init(startRadius: Double, endRadius: Double, startVertexKey: String, endVertexKey: String,
                stations: [Middle]) throws {
        self.startRadius = try requireInRange(startRadius, Self.radiusRange, "Enter a start radius from 0.001 to 100,000 mm.", fields: .amount)
        self.endRadius = try requireInRange(endRadius, Self.radiusRange, "Enter an end radius from 0.001 to 100,000 mm.", fields: .filletEndRadius)
        guard stations.count <= Self.maxStations else {
            throw ModelInputError("Use up to eight intermediate fillet radii.", fields: .filletMiddleRadius)
        }
        for (index, station) in stations.enumerated() {
            try requireInRange(station.radius, Self.radiusRange, "Enter a radius from 0.001 to 100,000 mm.", fields: .filletRadius(at: index))
            try requireInRange(station.percent, Self.percentRange, "Place each radius from 1% to 99% along the path.", fields: .filletPercent(at: index))
            if index > 0 && station.percent <= stations[index - 1].percent {
                throw ModelInputError("Enter positions in increasing order from the start of the path.", fields: .filletPercent(at: index))
            }
        }
        self.stations = stations
        guard startVertexKey.isProvenanceKey, endVertexKey.isProvenanceKey, startVertexKey != endVertexKey else {
            throw ModelInputError("Choose two distinct endpoints of the fillet path.", fields: .support)
        }
        self.startVertexKey = startVertexKey; self.endVertexKey = endVertexKey
    }
}

public struct TwoDistanceChamferParameters: Equatable, Sendable {
    public static let distanceRange = ModelLimits.positiveLength
    /// Setback measured on the reference face.
    public let distance: Double
    /// Setback measured on the other face of each edge.
    public let otherDistance: Double

    public init(distance: Double, otherDistance: Double) throws {
        self.distance = try requireInRange(distance, Self.distanceRange, "Enter a reference-face distance from 0.001 to 100,000 mm.", fields: .amount)
        self.otherDistance = try requireInRange(otherDistance, Self.distanceRange, "Enter an other-face distance from 0.001 to 100,000 mm.", fields: .otherChamferDistance)
    }
}

public struct DistanceAngleChamferParameters: Equatable, Sendable {
    public static let distanceRange = ModelLimits.positiveLength
    public static let angleRange = ModelLimits.openStraightAngle
    /// Setback measured on the reference face.
    public let distance: Double
    /// Angle between the bevel and the reference face, in radians.
    public let angle: Double

    public init(distance: Double, angle: Double) throws {
        self.distance = try requireInRange(distance, Self.distanceRange, "Enter a reference-face distance from 0.001 to 100,000 mm.", fields: .amount)
        self.angle = try requireInRange(angle, Self.angleRange, "Enter a chamfer angle greater than 0° and less than 180°.", fields: .chamferAngle)
    }
}

public struct RigidTransform: Codable, Equatable, Sendable {
    public enum Pivot: Equatable, Sendable, Codable {
        case bodyCentroid, custom(SIMD3<Double>)

        private enum Kind: String, Codable { case bodyCentroid, custom }

        private static let allowedKeys: Set<String> = ["kind", "point"]

        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            switch try o.get("kind") as Kind {
            case .bodyCentroid:
                guard !o.contains("point") else { throw SketchError.invalid("A body centroid pivot cannot include custom coordinates.") }
                self = .bodyCentroid
            case .custom:
                self = .custom(try o.getVector3("point", message: "A custom pivot requires exactly three coordinates."))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var o = encoder.container(keyedBy: WireKey.self)
            switch self {
            case .bodyCentroid: try o.encode(Kind.bodyCentroid, forKey: "kind")
            case .custom(let p): try o.encode(Kind.custom, forKey: "kind"); try o.encode([p.x, p.y, p.z], forKey: "point")
            }
        }
    }

    public struct FaceAlignment: Codable, Equatable, Sendable {
        public enum NormalRelation: String, CaseIterable, Codable, Sendable { case opposed, same }
        public enum ReferenceKind: String, Codable, Sendable { case planarFace, circularEdge }

        public static let gapRange = ModelLimits.signedOffset
        public static let twistRange = ModelLimits.signedFullTurn

        public let gap: Double, twist: Double
        public let normalRelation: NormalRelation, referenceKind: ReferenceKind

        public init(gap: Double = 0, twist: Double = 0, normalRelation: NormalRelation = .opposed,
                    referenceKind: ReferenceKind = .planarFace) throws {
            let dimension = referenceKind == .planarFace ? "a face gap" : "an axial offset"
            self.gap = try requireInRange(gap, Self.gapRange, "Enter \(dimension) from −100,000 to 100,000 mm.", fields: .alignmentGap)
            self.twist = try requireInRange(twist, Self.twistRange, "Enter a twist from −360° to 360°.", fields: .alignmentTwist)
            self.normalRelation = normalRelation; self.referenceKind = referenceKind
        }

        private static let allowedKeys: Set<String> = ["gap", "twist", "normalRelation", "referenceKind"]

        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(gap: o.get("gap"), twist: o.get("twist"), normalRelation: o.get("normalRelation"),
                          referenceKind: o.get("referenceKind", default: .planarFace))
        }

        public func encode(to encoder: Encoder) throws {
            var o = encoder.container(keyedBy: WireKey.self)
            try o.encode(gap, forKey: "gap"); try o.encode(twist, forKey: "twist"); try o.encode(normalRelation, forKey: "normalRelation")
            try o.encodeIfNotDefault(referenceKind, default: .planarFace, forKey: "referenceKind")
        }
    }

    public var rotation: SIMD3<Double>
    public var translation: SIMD3<Double>
    public let faceAlignment: FaceAlignment?
    public var pivot: Pivot?
    public static let pivotRange = ModelLimits.signedOffset

    public init(rotation: SIMD3<Double> = .zero, translation: SIMD3<Double> = .zero, pivot: Pivot? = nil) {
        self.rotation = rotation; self.translation = translation; self.pivot = pivot; faceAlignment = nil
    }
    public init(faceAlignment: FaceAlignment) {
        rotation = .zero; translation = .zero; pivot = nil; self.faceAlignment = faceAlignment
    }

    private static let allowedKeys: Set<String> = ["rotation", "translation", "faceAlignment", "pivot"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: Self.allowedKeys)
        rotation = try object.get("rotation"); translation = try object.get("translation")
        faceAlignment = try object.getIfPresent("faceAlignment")
        pivot = try object.getPresent("pivot")
        guard faceAlignment == nil || (rotation == .zero && translation == .zero) else {
            throw SketchError.invalid("An aligned move cannot mix reference placement with world-axis values.")
        }
        try validatePivot()
    }

    func validatePivot() throws {
        guard faceAlignment == nil || pivot == nil else {
            throw SketchError.invalid("An aligned move cannot include a world-axis pivot.")
        }
        if case .custom(let point)? = pivot {
            for axis in 0..<3 {
                try requireInRange(point[axis], Self.pivotRange, "Enter a pivot coordinate from −100,000 to 100,000 mm.", fields: .pivot(axis))
            }
        }
    }
}

public struct BodyScaleParameters: Codable, Equatable, Sendable {
    public let factor: Double
    public let pivot: RigidTransform.Pivot?

    public init(factor: Double, pivot: RigidTransform.Pivot? = nil) throws {
        guard factor.isFinite, factor > 0, factor != 1 else {
            throw ModelInputError("Enter a finite, positive scale factor other than 1.", fields: .amount)
        }
        try RigidTransform(pivot: pivot).validatePivot()
        self.factor = factor
        self.pivot = pivot
    }

    private static let allowedKeys: Set<String> = ["factor", "pivot"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(factor: object.get("factor"), pivot: object.getPresent("pivot"))
    }
}

public struct ImportedPart: Codable, Equatable, Sendable {
    public let bodyId: CADID, partKey: String, instancePath: [String], instanceNames: [String]
    public let bodySlot: Int, sourceUnit: String, millimetersPerSourceUnit: Double, rgba: [Double]?, payloadPath: String

    public init(bodyId: CADID, partKey: String, payload: CADID, instancePath: [String] = [], instanceNames: [String] = [],
                bodySlot: Int = 0, sourceUnit: String = "mm", millimetersPerSourceUnit: Double = 1, rgba: [Double]? = nil) {
        self.init(bodyId: bodyId, partKey: partKey, payloadPath: "geometry/\(payload).brep", instancePath: instancePath,
                  instanceNames: instanceNames, bodySlot: bodySlot, sourceUnit: sourceUnit,
                  millimetersPerSourceUnit: millimetersPerSourceUnit, rgba: rgba)
    }

    private init(bodyId: CADID, partKey: String, payloadPath: String, instancePath: [String], instanceNames: [String],
                 bodySlot: Int, sourceUnit: String, millimetersPerSourceUnit: Double, rgba: [Double]?) {
        self.bodyId = bodyId; self.partKey = partKey; self.instancePath = instancePath
        self.instanceNames = instanceNames.contains { !$0.isEmpty } ? instanceNames.map(Self.instanceName) : []
        self.bodySlot = bodySlot; self.sourceUnit = sourceUnit; self.millimetersPerSourceUnit = millimetersPerSourceUnit
        self.rgba = rgba; self.payloadPath = payloadPath
    }

    /// The saved form of an occurrence name, limited to the length that decoding accepts.
    static func instanceName(_ name: String) -> String { String(name.unicodeScalars.prefix(128)) }

    func assigningBodyID(_ id: CADID, payloadPath: String? = nil) -> Self {
        Self(bodyId: id, partKey: partKey, payloadPath: payloadPath ?? self.payloadPath, instancePath: instancePath, instanceNames: instanceNames,
             bodySlot: bodySlot, sourceUnit: sourceUnit, millimetersPerSourceUnit: millimetersPerSourceUnit, rgba: rgba)
    }

    private static let allowedKeys: Set<String> = [
        "bodyId", "partKey", "instancePath", "instanceNames", "bodySlot",
        "sourceUnit", "millimetersPerSourceUnit", "rgba", "payloadPath"
    ]

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: Self.allowedKeys)
        bodyId = try object.get("bodyId"); partKey = try object.get("partKey")
        let path: [String] = try object.get("instancePath"); instancePath = path
        let names: [String]? = try object.getIfPresent("instanceNames")
        guard names.map({ $0.count == path.count && $0.allSatisfy { $0.unicodeScalars.count <= 128 } }) ?? true else {
            throw SketchError.invalid("Invalid STEP occurrence names.")
        }
        instanceNames = names.flatMap { values in values.contains { !$0.isEmpty } ? values : nil } ?? []
        bodySlot = try object.get("bodySlot"); sourceUnit = try object.get("sourceUnit")
        millimetersPerSourceUnit = try object.get("millimetersPerSourceUnit")
        rgba = try object.getIfPresent("rgba"); payloadPath = try object.get("payloadPath")
        guard bodySlot >= 0, millimetersPerSourceUnit.isFinite, millimetersPerSourceUnit > 0,
              rgba.map({ $0.count == 4 && $0.allSatisfy { (0...1).contains($0) } }) ?? true else {
            throw SketchError.invalid("Invalid STEP body metadata.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(bodyId, forKey: "bodyId"); try object.encode(partKey, forKey: "partKey")
        try object.encode(instancePath, forKey: "instancePath")
        if !instanceNames.isEmpty { try object.encode(instanceNames, forKey: "instanceNames") }
        try object.encode(bodySlot, forKey: "bodySlot"); try object.encode(sourceUnit, forKey: "sourceUnit")
        try object.encode(millimetersPerSourceUnit, forKey: "millimetersPerSourceUnit")
        try object.encode(rgba, forKey: "rgba"); try object.encode(payloadPath, forKey: "payloadPath")
    }
}

struct SweepCapKeys: Codable, Equatable, Sendable {
    let start: String, end: String
    init(start: String, end: String) { self.start = start; self.end = end }

    private static let allowedKeys: Set<String> = ["start", "end"]

    init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: Self.allowedKeys)
        self.init(start: try object.get("start"), end: try object.get("end"))
        guard start != end, [start, end].allSatisfy({ $0.hasPrefix("shape/") && $0.dropFirst(6).isLowercaseSHA256Hex }) else {
            throw SketchError.invalid("Invalid sweep cap provenance keys.")
        }
    }
}

public struct FeatureOutput: Codable, Equatable, Sendable {
    public enum Disposition: String, Codable, Sendable { case create, update }
    public let bodyId: CADID, disposition: Disposition, provenanceKey: String
    let sweepCaps: SweepCapKeys?
    public init(_ id: CADID, _ disposition: Disposition, _ key: String) { self.init(id, disposition, key, sweepCaps: nil) }
    init(_ id: CADID, _ disposition: Disposition, _ key: String, sweepCaps: SweepCapKeys?) {
        bodyId = id; self.disposition = disposition; provenanceKey = key; self.sweepCaps = sweepCaps
    }
    static func updating(_ id: CADID) -> Self { .init(id, .update, "target/\(id)") }
    private static let allowedKeys: Set<String> = ["bodyId", "disposition", "provenanceKey", "sweepCaps"]
    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: Self.allowedKeys)
        self.init(try object.get("bodyId"), try object.get("disposition"), try object.get("provenanceKey"),
                  sweepCaps: try object.getIfPresent("sweepCaps"))
        guard provenanceKey.isProvenanceKey else { throw SketchError.invalid("Invalid body provenance key.") }
    }
}

public struct LoftOnBodyParameters: Equatable, Sendable {
    public let mode: ExtrudeParameters.Mode
    public let wallThickness: Double?

    public init(mode: ExtrudeParameters.Mode, wallThickness: Double? = nil) throws {
        guard mode != .newBody else {
            throw ModelInputError("Choose Join or Cut when Loft uses a target body.", fields: .target)
        }
        if let wallThickness { try Feature.validateLoftWallThickness(wallThickness) }
        self.mode = mode
        self.wallThickness = wallThickness
    }
}

public enum FittedPartKind: String, Codable, CaseIterable, Sendable {
    case enclosure, bracket, sleeve

    public var title: String {
        switch self {
        case .enclosure: "Open Enclosure"
        case .bracket: "L Bracket"
        case .sleeve: "Adapter Sleeve"
        }
    }
}

public struct FittedPartParameters: Codable, Equatable, Sendable {
    public static let clearanceRange = 0.0...100_000.0
    public static let thicknessRange = ModelLimits.positiveLength
    public let kind: FittedPartKind
    public let clearance, thickness: Double
    public let followsSource: Bool
    public let fixedPlacement: FittedPartPlacement?

    public init(kind: FittedPartKind, clearance: Double, thickness: Double, followsSource: Bool = true,
                fixedPlacement: FittedPartPlacement? = nil) throws {
        self.kind = kind
        self.clearance = try requireInRange(clearance, Self.clearanceRange, "Enter a clearance from 0 to 100,000 mm.", fields: .fitClearance)
        self.thickness = try requireInRange(thickness, Self.thicknessRange, "Enter a thickness from 0.001 to 100,000 mm.", fields: .amount)
        guard followsSource == (fixedPlacement == nil) else {
            throw SketchError.invalid("An independently placed fitted part needs a saved placement.")
        }
        try fixedPlacement?.validate()
        self.followsSource = followsSource; self.fixedPlacement = fixedPlacement
    }

    private static let allowedKeys: Set<String> = ["kind", "clearance", "thickness", "followsSource", "fixedPlacement"]

    public init(from decoder: Decoder) throws {
        let values = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(kind: values.get("kind"), clearance: values.get("clearance"), thickness: values.get("thickness"),
                      followsSource: values.get("followsSource"), fixedPlacement: values.getPresent("fixedPlacement"))
    }
}

/// An explicit refresh anchor, never an upstream dependency. Rebuild reads the
/// accepted local feature even when the parent document is closed.
public struct AssemblyReferenceAnchor: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case edge, boundary, stop }
    public let parent, occurrence, neighbor: CADID
    public let parentRevision: UInt64
    public let kind: Kind
    public let key: String
    public let entities: [CADID]
    public let clearance: Double

    public init(parent: CADID, occurrence: CADID, neighbor: CADID, parentRevision: UInt64, kind: Kind,
                key: String, entities: [CADID], clearance: Double) {
        self.parent = parent; self.occurrence = occurrence; self.neighbor = neighbor
        self.parentRevision = parentRevision; self.kind = kind; self.key = key
        self.entities = entities; self.clearance = clearance
    }
}

public struct Feature: Identifiable, Codable, Equatable, Sendable {
    public static let loftSectionCount = 2...8
    public static let loftWallThicknessRange = ModelLimits.positiveLength

    public var splitSketchPlane: CADID? {
        guard case .bodySplit = parameters, inputs.count == 2, case .profile(let sketch) = inputs[1] else { return nil }
        return sketch
    }
    public static let booleanToolLimit = 32

    public enum Parameters: Equatable, Sendable {
        case sketch(SketchParameters), extrude(ExtrudeParameters), revolve(RevolveParameters), hole(HoleParameters), thread(ThreadParameters)
        case sheetMetal(SheetMetalParameters)
        case spurGear(SpurGearParameters)
        case gearRack(GearRackParameters)
        case helicalCoil(HelicalCoilParameters)
        case spatial(SpatialFeature)
        case socketHeadFastener(SocketHeadFastenerParameters)
        case leadScrew(LeadScrewParameters), matchingNut(MatchingNutParameters)
        case loft, hollowLoft(wallThickness: Double), loftOnBody(LoftOnBodyParameters), sweep(SweepParameters)
        case boolean(BooleanOperation, keepTool: Bool = false, partition: Bool = false)
        case localFace(LocalFaceParameters)
        case fillet(Double), chamfer(Double), shell(ShellParameters), draft(DraftParameters)
        case cornerFillet(CornerFilletParameters)
        case variableFillet(VariableFilletParameters)
        case twoDistanceChamfer(TwoDistanceChamferParameters), distanceAngleChamfer(DistanceAngleChamferParameters)
        case transform(RigidTransform), bodyScale(BodyScaleParameters)
        case pathPattern(BodyPathPatternParameters)
        case pointPattern(BodyPointPatternParameters)
        case bodyPattern(BodyPatternParameters), bodyMirror(BodyMirrorParameters), bodySplit(BodySplitParameters), bodyInstance(RigidTransform)
        case repeatFeature(FeatureRepeatParameters)
        case fittedPart(FittedPartParameters)
        case importSTEP(String, [ImportedPart])

        /// Stable identity shared by regeneration, manifest validation and independent copies.
        func generatedBodyKey(for id: CADID) -> String? {
            switch self {
            case .sheetMetal: Feature.sheetMetalOutputKey(for: id)
            case .spurGear: Feature.spurGearOutputKey(for: id)
            case .gearRack: Feature.gearRackOutputKey(for: id)
            case .spatial: "spatial/\(id)"
            case .helicalCoil: Feature.helicalCoilOutputKey(for: id)
            case .socketHeadFastener: Feature.socketHeadFastenerOutputKey(for: id)
            case .leadScrew: Feature.leadScrewOutputKey(for: id)
            case .matchingNut: Feature.matchingNutOutputKey(for: id)
            default: nil
            }
        }

        public var title: String {
            switch self {
            case .sketch: "Sketch"; case .extrude(let p): p.mode == .cut ? "Cut" : "Extrude"
            case .revolve: "Revolve"; case .loft, .hollowLoft, .loftOnBody: "Loft"; case .sweep: "Sweep"; case .hole: "Hole"
            case .thread: "Thread"
            case .sheetMetal: "Sheet Metal"
            case .spurGear: "Spur Gear"
            case .gearRack: "Gear Rack"
            case .spatial(let value): value.title
            case .helicalCoil: "Helical Coil"
            case .socketHeadFastener: "Socket Head Fastener Blank"
            case .leadScrew: "Lead Screw"; case .matchingNut: "Matching Nut"
            case .boolean(let operation, _, _): "Boolean \(operation.title)"
            case .fillet, .cornerFillet, .variableFillet: "Fillet"
            case .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: "Chamfer"
            case .localFace(let p): p.operation.title
            case .shell: "Shell"; case .draft: "Draft Faces"; case .transform: "Move / Rotate"
            case .pathPattern: "Path Pattern"
            case .pointPattern: "Sketch Point Pattern"
            case .bodyPattern: "Body Pattern"; case .bodyMirror: "Mirror Body"; case .bodySplit: "Split Body"; case .bodyScale: "Scale Body"
            case .repeatFeature: "Repeat Feature"
            case .bodyInstance: "Linked Instance"
            case .fittedPart: "Fitted Part"
            case .importSTEP: "Import STEP"
            }
        }

        public var isLoft: Bool { loftMode != nil }
        public var loftMode: ExtrudeParameters.Mode? {
            switch self {
            case .loft, .hollowLoft: .newBody
            case .loftOnBody(let parameters): parameters.mode
            default: nil
            }
        }
        public var loftWallThickness: Double? {
            switch self {
            case .hollowLoft(let thickness): thickness
            case .loftOnBody(let parameters): parameters.wallThickness
            default: nil
            }
        }
    }
    public let id: CADID
    public var name: String
    public var enabled: Bool
    public var inputs: [FeatureInput]
    public var parameters: Parameters
    public var expressions: [FeatureExpression]
    public var outputs: [FeatureOutput]
    public var componentID: CADID?
    public internal(set) var assemblySource: LinkedAssemblySource?
    public var contextAnchor: AssemblyReferenceAnchor?
    /// Shared occurrences reference definition-space geometry. Their component owns the world pose.
    public var instanceFamily: CADID?
    public private(set) var requiresExplicitTangentEdges = true

    public static func bodyInstanceOutputKey(for source: CADID) -> String { "instance/\(source)" }
    public static func fittedPartOutputKey(for feature: CADID) -> String { "fit/\(feature)" }
    static func sheetMetalOutputKey(for feature: CADID) -> String { "sheet-metal/\(feature)" }
    static func spurGearOutputKey(for feature: CADID) -> String { "spur-gear/\(feature)" }
    static func gearRackOutputKey(for feature: CADID) -> String { "gear-rack/\(feature)" }
    static func helicalCoilOutputKey(for feature: CADID) -> String { "helical-coil/\(feature)" }
    static func socketHeadFastenerOutputKey(for feature: CADID) -> String { "socket-head-fastener/\(feature)" }
    static func leadScrewOutputKey(for feature: CADID) -> String { "lead-screw/\(feature)" }
    static func matchingNutOutputKey(for feature: CADID) -> String { "matching-nut/\(feature)" }

    public var sketchPlaneInputs: [FeatureInput] { Array(inputs.prefix { !$0.isProjectedEdge }) }
    public var projectedEdgeInputs: [FeatureInput] { inputs.filter(\.isProjectedEdge) }

    public var booleanTools: [BodyVersion] {
        guard case .boolean = parameters else { return [] }
        return inputs.dropFirst().compactMap { if case .tool(let version) = $0 { version } else { nil } }
    }

    public static let profileCutTargetCount = 2...64

    private var profileScope: (mode: ExtrudeParameters.Mode, multiple: Bool)? {
        switch parameters {
        case .extrude(let value) where value.mode != .newBody: (value.mode, value.multipleTargets)
        case .revolve(let value) where value.mode != .newBody: (value.mode, value.multipleTargets)
        default: nil
        }
    }

    public var isScopedProfileCut: Bool { isScopedProfileOperation && profileScope?.mode == .cut }
    public var isScopedProfileJoin: Bool { isScopedProfileOperation && profileScope?.mode == .join }
    public var isScopedProfileOperation: Bool { profileScope?.multiple == true }

    public var repeatSourceMode: FeatureRepeatParameters.Mode? {
        switch parameters {
        case .hole(let hole) where hole.depth != .toFace && hole.pattern == nil && (hole.sketchCenters?.count ?? 1) == 1:
            return .cut
        case .extrude(let extrusion) where extrusion.extent == .distance && extrusion.pattern == nil:
            if extrusion.mode == .cut { return .cut }
            if extrusion.mode == .join, !extrusion.multipleTargets { return .join }
            return nil
        default: return nil
        }
    }

    public var repeatSourceID: CADID? {
        guard case .repeatFeature = parameters, case .featureSource(let id)? = inputs.first else { return nil }
        return id
    }

    public var repeatTargets: [BodyVersion] {
        guard case .repeatFeature = parameters else { return [] }
        return inputs.dropFirst().compactMap { if case .target(let version) = $0 { version } else { nil } }
    }

    func validatedRepeatInputs(mode: FeatureRepeatParameters.Mode) throws -> (source: CADID, targets: [BodyVersion]) {
        guard let source = repeatSourceID, source != id else {
            throw GeometryFailure(.invalidInput, "Choose an earlier Hole or Extrude to repeat.", fields: .profile)
        }
        let targets = repeatTargets
        guard targets.count == inputs.count - 1, Set(targets.map(\.bodyId)).count == targets.count,
              (mode == .join ? targets.count == 1 : (1...HoleParameters.targetCount.upperBound).contains(targets.count)) else {
            throw GeometryFailure(.invalidInput, "Choose the source feature's distinct target bodies.", fields: .target)
        }
        return (source, targets)
    }

    public var profileCutTargets: [BodyVersion] { profileScope?.mode == .cut ? profileOperationTargets : [] }
    public var profileJoinTargets: [BodyVersion] { profileScope?.mode == .join ? profileOperationTargets : [] }

    public var profileOperationTargets: [BodyVersion] {
        guard profileScope != nil else { return [] }
        return inputs.dropFirst().compactMap { if case .target(let version) = $0 { version } else { nil } }
    }

    func validatedScopedProfileInputs(capturing: Bool = false) throws -> [BodyVersion] {
        guard case .profile? = inputs.first else {
            throw GeometryFailure(.invalidInput, "Choose a sketch profile.", fields: .profile)
        }
        var scope = inputs.dropFirst()
        if case .revolve(let value) = parameters, value.axis == .referenceEdge {
            guard case .edge(_, let key)? = scope.last, key.isProvenanceKey else {
                throw GeometryFailure(.reference, "Choose a persistent straight edge for the revolve axis.", fields: .axis)
            }
            scope = scope.dropLast()
        }
        if capturing {
            guard scope.isEmpty, outputs.isEmpty else {
                throw GeometryFailure(.invalidInput, "Capture requires a profile recipe without saved target bodies.", fields: .target)
            }
        } else if !Self.profileCutTargetCount.contains(scope.count) {
            throw GeometryFailure(.invalidInput, "Choose between 2 and \(Self.profileCutTargetCount.upperBound) target bodies.", fields: .target)
        }
        var bodies: Set<CADID> = []
        return try scope.enumerated().map { index, input in
            guard case .target(let version) = input, bodies.insert(version.bodyId).inserted else {
                throw GeometryFailure(.invalidInput, "Choose a distinct body for target \(index + 1).", fields: .target, inputIndex: index)
            }
            return version
        }
    }

    public var isMidplaneSketch: Bool {
        guard case .sketch = parameters else { return false }
        let supports = sketchPlaneInputs
        return supports.count == 2 && supports.allSatisfy { if case .face = $0 { true } else { false } }
    }

    public var isAngledSketch: Bool {
        guard case .sketch = parameters else { return false }
        let supports = sketchPlaneInputs
        guard supports.count == 2, case .face(let support, _) = supports[0],
              case .edge(let hinge, _) = supports[1] else { return false }
        return support == hinge
    }

    public var isThreeVertexSketch: Bool {
        guard case .sketch = parameters else { return false }
        let supports = sketchPlaneInputs
        return supports.count == 3 && supports.allSatisfy { if case .vertex = $0 { true } else { false } }
    }

    public init(_ parameters: Parameters, inputs: [FeatureInput], name: String? = nil, id: CADID = CADID(),
                enabled: Bool = true, outputs: [FeatureOutput] = [], expressions: [FeatureExpression] = [],
                componentID: CADID? = nil) {
        self.id = id; self.name = name ?? parameters.title; self.enabled = enabled
        self.inputs = inputs; self.parameters = parameters; self.outputs = outputs; self.expressions = expressions
        self.componentID = componentID
    }

    func permitsExternalComponentInput(_ input: FeatureInput, at index: Int) -> Bool {
        switch (parameters, input) {
        case (_, .projectedEdge), (.boolean, .tool),
             (.bodyInstance, .target), (.fittedPart, .target), (.matchingNut, .target): true
        case (.sketch(let sketch), .face): sketch.usesPlacedFaceSupport && index == 0
        case (.socketHeadFastener(let blank), .edge): blank.seatAlignment != nil && index == 0
        case (.transform(let transform), .face), (.transform(let transform), .edge), (.transform(let transform), .vertex):
            transform.faceAlignment != nil && index == 2
        default: false
        }
    }

    mutating func preserveLegacyTangentEdges(from previous: Feature?) {
        requiresExplicitTangentEdges = true
        guard let previous, !previous.requiresExplicitTangentEdges, inputs.first == previous.inputs.first else { return }
        switch (parameters, previous.parameters) {
        case (.fillet, .fillet), (.chamfer, .chamfer): requiresExplicitTangentEdges = edgeKeys != previous.edgeKeys
        default: break
        }
    }

    mutating func copyTangentEdgeBehavior(from previous: Feature) {
        requiresExplicitTangentEdges = previous.requiresExplicitTangentEdges
    }

    private var edgeKeys: Set<String> {
        Set(inputs.compactMap { if case .edge(_, let key) = $0 { key } else { nil } })
    }

    private func firstTarget(_ message: String, fields: ModelInputError.Field...) throws -> BodyVersion {
        guard case .target(let target)? = inputs.first else {
            throw GeometryFailure(.invalidInput, message, fields: fields)
        }
        return target
    }

    private func firstTargetModelError(_ message: String) throws -> BodyVersion {
        guard case .target(let target)? = inputs.first else { throw ModelInputError(message, fields: .target) }
        return target
    }

    func validatedBooleanInputs() throws -> (target: BodyVersion, tools: [BodyVersion]) {
        let target = try firstTarget("Choose a target body for the Boolean.", fields: .target)
        guard (1...Self.booleanToolLimit).contains(inputs.count - 1) else {
            throw GeometryFailure(.invalidInput, "Choose between 1 and \(Self.booleanToolLimit) tool bodies.", fields: .tool)
        }
        var bodies: Set<CADID> = [target.bodyId]
        let tools = try inputs.dropFirst().enumerated().map { index, input -> BodyVersion in
            guard case .tool(let tool) = input, bodies.insert(tool.bodyId).inserted else {
                throw GeometryFailure(.invalidInput, "Choose a distinct body for tool \(index + 1).", fields: .tool, inputIndex: index)
            }
            return tool
        }
        return (target, tools)
    }

    func validatedEdgeInputs() throws -> (target: BodyVersion, edges: [String]) {
        let target = try firstTarget("Select the body whose edges you want to modify.")
        guard inputs.count >= 2 else { throw GeometryFailure(.missingInput, "Select at least one edge.", fields: .edges) }
        let edges = try inputs.dropFirst().map { input in
            guard case .edge(let owner, let key) = input, owner == target else {
                throw GeometryFailure(.reference, "The selected edge belongs to a different body version.", fields: .edges)
            }
            return key
        }
        return (target, edges)
    }

    public var isScopedHole: Bool {
        if case .hole(let parameters) = parameters { return parameters.multipleTargets }
        return false
    }

    public var isSketchPlaneHole: Bool {
        if case .hole(let parameters) = parameters { return parameters.sketchDirection != nil }
        return false
    }

    /// Stocks in selection order. For face placement the first stock owns the entry face.
    public var holeTargets: [BodyVersion] {
        guard case .hole = parameters else { return [] }
        return inputs.compactMap { if case .target(let version) = $0 { version } else { nil } }
    }

    struct HoleInputs {
        let targets: [BodyVersion]
        let entry: (owner: BodyVersion, key: String)?
        let end: (version: BodyVersion, key: String)?
        let sketch: CADID?
    }

    func validatedHoleInputs(_ parameters: HoleParameters) throws -> HoleInputs {
        if parameters.sketchDirection != nil {
            guard case .profile(let sketch)? = inputs.last else {
                throw ModelInputError("Choose a sketch plane and its hole centers.", fields: .profile)
            }
            let stock = inputs.dropLast()
            guard HoleParameters.sketchTargetCount.contains(stock.count), parameters.multipleTargets == (stock.count > 1) else {
                throw ModelInputError("Choose from 1 to \(HoleParameters.sketchTargetCount.upperBound) hole target bodies.", fields: .target)
            }
            let targets = try Self.holeStocks(stock, first: nil)
            return HoleInputs(targets: targets, entry: nil, end: nil, sketch: sketch)
        }
        guard case .target(let target)? = inputs.first else { throw ModelInputError("Select a body for the hole.", fields: .target) }
        guard case .face(let owner, let entry)? = inputs.dropFirst().first, owner == target else {
            throw ModelInputError("Select a planar face on the target body.", fields: .support)
        }
        var tail = inputs.dropFirst(2)
        let sketch: CADID?
        if parameters.sketchCenters != nil {
            guard case .profile(let id)? = tail.last else { throw ModelInputError("Choose a sketch for the hole centers.", fields: .profile) }
            sketch = id; tail.removeLast()
        } else { sketch = nil }
        if parameters.depth == .toFace {
            guard tail.count == 1, case .face(let version, let key)? = tail.first, key.isProvenanceKey else {
                throw ModelInputError("Choose a persistent planar end face for the hole.", fields: .endFace)
            }
            return HoleInputs(targets: [target], entry: (target, entry), end: (version, key), sketch: sketch)
        }
        if parameters.multipleTargets {
            guard entry.isProvenanceKey else {
                throw ModelInputError("Choose a persistent planar entry face for the hole.", fields: .support)
            }
            guard HoleParameters.targetCount.contains(tail.count + 1) else {
                throw ModelInputError("Choose between 2 and \(HoleParameters.targetCount.upperBound) target bodies.", fields: .target)
            }
            let additional = try Self.holeStocks(tail, first: target)
            return HoleInputs(targets: [target] + additional, entry: (target, entry), end: nil, sketch: sketch)
        }
        guard tail.isEmpty else { throw ModelInputError("An end face requires the To Face hole depth.", fields: .endFace) }
        return HoleInputs(targets: [target], entry: (target, entry), end: nil, sketch: sketch)
    }

    private static func holeStocks(_ inputs: ArraySlice<FeatureInput>, first: BodyVersion?) throws -> [BodyVersion] {
        var distinct = Set(first.map { [$0.bodyId] } ?? [])
        return try inputs.enumerated().map { offset, input in
            guard case .target(let version) = input, distinct.insert(version.bodyId).inserted else {
                let slot = offset + (first == nil ? 1 : 2)
                throw ModelInputError("Choose a distinct body for target \(slot).", fields: .target)
            }
            return version
        }
    }

    func validatedVariableFilletInputs() throws -> (target: BodyVersion, edge: String) {
        let target = try firstTargetModelError("Choose the body to fillet.")
        guard inputs.count == 2, case .edge(let owner, let edge) = inputs[1], owner == target, edge.isProvenanceKey else {
            throw ModelInputError("Choose one edge on the body to start the fillet.", fields: .edges)
        }
        return (target, edge)
    }

    func validatedFaceChamferInputs() throws -> (target: BodyVersion, face: String, edges: [String]) {
        let target = try firstTargetModelError("Choose the body to chamfer.")
        guard case .face(let owner, let face)? = inputs.dropFirst().first, owner == target, face.isProvenanceKey else {
            throw ModelInputError("Choose a reference face on the body to chamfer.", fields: .support)
        }
        let edges = try inputs.dropFirst(2).map { input in
            guard case .edge(let owner, let key) = input, owner == target, key.isProvenanceKey else {
                throw ModelInputError("Choose edges on the body to chamfer.", fields: .edges)
            }
            return key
        }
        guard !edges.isEmpty, Set(edges).count == edges.count else {
            throw ModelInputError("Choose one or more distinct chamfer edges.", fields: .edges)
        }
        return (target, face, edges)
    }

    var loftOutputKey: String { "loft/\(id)" }
    var sweepOutputKey: String { "sweep/\(id)" }

    static func validateLoftWallThickness(_ thickness: Double) throws {
        try requireInRange(thickness, loftWallThicknessRange, "Enter a loft wall thickness from 0.001 to 100,000 mm.", fields: .amount)
    }

    func validatedSweepProfiles() throws -> (section: CADID, path: CADID) {
        guard case .profile(let section)? = inputs.first else {
            throw GeometryFailure(.invalidInput, "Choose a section sketch and a path sketch for Sweep.", fields: .profile, .path)
        }
        guard case .profile(let path)? = inputs.dropFirst().first, path != section else {
            throw GeometryFailure(.invalidInput, "Choose a different sketch for the sweep path.", fields: .path)
        }
        return (section, path)
    }

    func validatedSweepInputs(for mode: ExtrudeParameters.Mode) throws -> (section: CADID, path: CADID, target: BodyVersion?) {
        let (section, path) = try validatedSweepProfiles()
        if mode == .newBody {
            guard inputs.count == 2 else {
                throw GeometryFailure(.invalidInput, "Sweep in New Body mode cannot have a target body.", fields: .target)
            }
            return (section, path, nil)
        }
        guard inputs.count == 3, case .target(let target) = inputs[2] else {
            throw GeometryFailure(.invalidInput, "Choose a target body for the sweep.", fields: .target)
        }
        return (section, path, target)
    }

    public func validatedLoftInputs() throws -> (profiles: [CADID], target: BodyVersion?, rail: CADID?) {
        let target: BodyVersion?
        if case .loftOnBody = parameters {
            guard case .target(let version)? = inputs.first else {
                throw GeometryFailure(.invalidInput, "Choose a target body for Loft.", fields: .target)
            }
            target = version
        } else { target = nil }
        let rail: CADID? = if case .featureSource(let id)? = inputs.last { id } else { nil }
        let sections = inputs.dropFirst(target == nil ? 0 : 1).dropLast(rail == nil ? 0 : 1)
        guard Self.loftSectionCount.contains(sections.count) else {
            throw GeometryFailure(.invalidInput, "Choose 2 to 8 sketch sections for the loft.", fields: .profile)
        }
        var seen: Set<CADID> = []
        let profiles = try sections.map { input in
            guard case .profile(let id) = input, seen.insert(id).inserted else {
                throw GeometryFailure(.invalidInput, "Choose a different sketch for each loft section.", fields: .profile)
            }
            return id
        }
        if let rail, seen.contains(rail) {
            throw GeometryFailure(.invalidInput, "Choose a guide sketch separate from the loft sections.", fields: .path)
        }
        return (profiles, target, rail)
    }

    public func validatedShellInputs() throws -> (target: BodyVersion, openings: [String], walls: [String]) {
        guard case .shell(let shell) = parameters, case .target(let target)? = inputs.first else {
            throw GeometryFailure(.invalidInput, "Select a body to shell.", fields: .target)
        }
        if shell.method?.isThickening == true, inputs.count != 2 {
            throw GeometryFailure(.invalidInput, "Choose one face to thicken.", fields: .support)
        }
        let limit = shell.method != nil ? ShellParameters.maxOpenings : 1
        let wallCount = shell.wallThicknesses?.count ?? 0
        let openingCount = inputs.count - 1 - wallCount
        if shell.method?.isSealed == true {
            guard openingCount == 0 else {
                throw GeometryFailure(.invalidInput, "A sealed shell cannot remove faces.", fields: .support)
            }
        } else if !(1...limit).contains(openingCount) {
            throw GeometryFailure(.invalidInput, "Choose one opening for Enclosure or up to 16 for General Offset.", fields: .support)
        }
        var seen = Set<String>()
        let openings = try inputs.dropFirst().map { input in
            guard case .face(let owner, let key) = input, owner == target, key.isProvenanceKey,
                  seen.insert(key).inserted else {
                throw GeometryFailure(.invalidInput, "Choose distinct openings and retained walls on the same body.", fields: .support)
            }
            return key
        }
        return (target, Array(openings.dropLast(wallCount)), Array(openings.suffix(wallCount)))
    }

    public func validatedLocalFaceInputs() throws -> (target: BodyVersion, key: String, additional: [String], reference: BodyVersion?) {
        guard case .localFace(let p) = parameters, (2...33).contains(inputs.count),
              case .target(let version) = inputs[0], case .face(let owner, let key) = inputs[1],
              owner == version, key.isProvenanceKey else {
            throw GeometryFailure(.invalidInput, "Select a persistent face on the target solid.", fields: .support)
        }
        if p.operation == .wrap, inputs.count == 3, case .profile = inputs[2], p.relief?.label == nil, p.relief?.detail == nil {
            return (version, key, [], nil)
        }
        if p.operation == .fullRound || p.operation == .faceBlend || p.operation == .curvatureBlend || p.operation == .ribs {
            guard inputs.count == 3, case .face(let other, let side) = inputs[2],
                  owner == other, key != side, side.isProvenanceKey else {
                throw GeometryFailure(.invalidInput, "Choose two distinct adjacent faces on a single solid.", fields: .support)
            }
            return (version, key, [side], owner)
        }
        if p.operation == .replace {
            guard inputs.count == 3, case .face(let source, let plane) = inputs[2],
                  (source != owner || plane != key), plane.isProvenanceKey else {
                throw GeometryFailure(.invalidInput, "Select a different replacement plane.", fields: .support)
            }
            return (version, key, [plane], source)
        }
        var seen: Set<String> = [key]
        let additional = try inputs.dropFirst(2).map { input in
            guard p.operation == .remove || p.operation == .boreLayout, case .face(let source, let face) = input,
                  source == owner, face.isProvenanceKey, seen.insert(face).inserted else {
                throw GeometryFailure(.invalidInput, "Delete and Heal and Bore Layout require distinct faces on one body.", fields: .support)
            }
            return face
        }
        return (version, key, additional, nil)
    }

    func validatedDraftInputs() throws -> (target: BodyVersion, neutral: String, walls: [String]) {
        let target = try firstTarget("Select a body for Draft Faces.", fields: .target)
        guard case .face(let owner, let neutral)? = inputs.dropFirst().first, owner == target, neutral.isProvenanceKey else {
            throw GeometryFailure(.invalidInput, "Select a neutral face on the target body.", fields: .support)
        }
        guard inputs.count >= 3 else { throw GeometryFailure(.invalidInput, "Select at least one wall face to draft.", fields: .faces) }
        var seen: Set<String> = [neutral]
        let walls = try inputs.dropFirst(2).map { input in
            guard case .face(let owner, let wall) = input, owner == target, wall.isProvenanceKey else {
                throw GeometryFailure(.invalidInput, "Select wall faces on the target body.", fields: .faces)
            }
            guard seen.insert(wall).inserted else {
                throw GeometryFailure(.invalidInput, "Select each wall face once and keep the neutral face separate.", fields: .faces)
            }
            return wall
        }
        return (target, neutral, walls)
    }

    public func validatedThreadInputs() throws -> (target: BodyVersion, wall: String, rim: String) {
        let target = try firstTarget("Select a body for Thread.", fields: .target)
        guard case .face(let wallBody, let wall)? = inputs.dropFirst().first, wallBody == target, wall.isProvenanceKey else {
            throw GeometryFailure(.invalidInput, "Choose a cylindrical wall on the target body.", fields: .faces)
        }
        guard inputs.count == 3, case .edge(let rimBody, let rim) = inputs[2], rimBody == target, rim.isProvenanceKey else {
            throw GeometryFailure(.invalidInput, "Choose the circular starting rim of the wall.", fields: .edges)
        }
        return (target, wall, rim)
    }

    func validatedFastenerSeat(_ parameters: SocketHeadFastenerParameters) throws
        -> (version: BodyVersion, key: String, alignment: RigidTransform.FaceAlignment)? {
        guard let alignment = parameters.seatAlignment else {
            guard inputs.isEmpty else {
                throw GeometryFailure(.invalidInput, "Remove the seat reference or enable fastener placement.", fields: .support)
            }
            return nil
        }
        guard inputs.count == 1, case .edge(let version, let key) = inputs[0], key.isProvenanceKey else {
            throw GeometryFailure(.invalidInput, "Select one persistent circular edge for the fastener seat.", fields: .support)
        }
        return (version, key, alignment)
    }

    func validatedAlignmentInputs(for kind: RigidTransform.FaceAlignment.ReferenceKind) throws
        -> (moving: BodyVersion, movingKey: String, fixed: BodyVersion, fixedKey: String) {
        func reference(_ input: FeatureInput?) -> (BodyVersion, String)? {
            switch (kind, input) {
            case (.planarFace, .face(let version, let key)?), (.circularEdge, .edge(let version, let key)?):
                key.isProvenanceKey ? (version, key) : nil
            default: nil
            }
        }
        guard case .target(let moving)? = inputs.first else {
            throw GeometryFailure(.invalidInput, "Select the body to move.", fields: .target)
        }
        let label = kind == .planarFace ? "planar face" : "circular edge"
        guard let (owner, movingKey) = reference(inputs.dropFirst().first), owner == moving else {
            throw GeometryFailure(.invalidInput, "Select a \(label) on the moving body.", fields: kind == .planarFace ? .faces : .edges)
        }
        guard inputs.count == 3, let (fixed, fixedKey) = reference(inputs[2]), fixed.bodyId != moving.bodyId else {
            throw GeometryFailure(.invalidInput, "Select a \(label) on a different body.", fields: .support)
        }
        return (moving, movingKey, fixed, fixedKey)
    }

    private static let allowedKeys: Set<String> = [
        "id", "type", "name", "enabled", "inputs", "parameters", "outputs", "expressions", "componentId", "contextAnchor", "instanceFamily"
    ]
    private static let loftKeys: Set<String> = ["mode", "wallThickness"]
    private static let booleanKeys: Set<String> = ["operation", "keepTool", "partition"]
    private static let chamferKeys: Set<String> = ["distance", "explicitTangentEdges", "otherDistance", "angle"]
    private static let filletKeys: Set<String> = [
        "radius", "explicitTangentEdges", "cornerArms", "endRadius", "startVertexKey", "endVertexKey",
        "middleRadius", "middlePercent", "stations"
    ]
    private static let variableFilletKeys: [WireKey] = [
        "endRadius", "startVertexKey", "endVertexKey", "middleRadius", "middlePercent", "stations"
    ]
    private static let importSTEPKeys: Set<String> = ["sourceName", "solids", "assemblySource"]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        id = try o.get("id"); name = try o.get("name"); enabled = try o.get("enabled")
        inputs = try o.get("inputs"); outputs = try o.get("outputs")
        expressions = try o.getIfPresent("expressions", default: [])
        componentID = try o.getPresent("componentId")
        contextAnchor = try o.getPresent("contextAnchor")
        instanceFamily = try o.getPresent("instanceFamily")
        let body = try o.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
        let type: String = try o.get("type")
        func decode<T: Decodable>(_ make: (T) -> Parameters) throws -> Parameters { make(try o.get("parameters")) }
        switch type {
        case "sketch": parameters = try decode(Parameters.sketch); case "extrude": parameters = try decode(Parameters.extrude)
        case "revolve": parameters = try decode(Parameters.revolve); case "sweep": parameters = try decode(Parameters.sweep)
        case "hole": parameters = try decode(Parameters.hole); case "repeatFeature": parameters = try decode(Parameters.repeatFeature)
        case "thread": parameters = try decode(Parameters.thread); case "sheetMetal": parameters = try decode(Parameters.sheetMetal)
        case "spurGear": parameters = try decode(Parameters.spurGear); case "gearRack": parameters = try decode(Parameters.gearRack)
        case "spatial": parameters = try decode(Parameters.spatial); case "helicalCoil": parameters = try decode(Parameters.helicalCoil)
        case "socketHeadFastener": parameters = try decode(Parameters.socketHeadFastener)
        case "leadScrew": parameters = try decode(Parameters.leadScrew); case "matchingNut": parameters = try decode(Parameters.matchingNut)
        case "shell": parameters = try decode(Parameters.shell); case "localFace": parameters = try decode(Parameters.localFace)
        case "draft": parameters = try decode(Parameters.draft); case "transform": parameters = try decode(Parameters.transform)
        case "bodyScale": parameters = try decode(Parameters.bodyScale); case "pathPattern": parameters = try decode(Parameters.pathPattern)
        case "pointPattern": parameters = try decode(Parameters.pointPattern); case "bodyPattern": parameters = try decode(Parameters.bodyPattern)
        case "bodyMirror": parameters = try decode(Parameters.bodyMirror); case "bodySplit": parameters = try decode(Parameters.bodySplit)
        case "bodyInstance": parameters = try decode(Parameters.bodyInstance); case "fittedPart": parameters = try decode(Parameters.fittedPart)
        case "loft":
            try body.requireKeys(Self.loftKeys)
            let thickness: Double? = try body.getPresent("wallThickness")
            if let mode: ExtrudeParameters.Mode = try body.getPresent("mode") {
                parameters = .loftOnBody(try .init(mode: mode, wallThickness: thickness))
            } else if let thickness {
                try Self.validateLoftWallThickness(thickness); parameters = .hollowLoft(wallThickness: thickness)
            } else { parameters = .loft }
        case "boolean":
            try body.requireKeys(Self.booleanKeys)
            parameters = .boolean(try body.get("operation"), keepTool: try body.get("keepTool", default: false),
                                  partition: try body.get("partition", default: false))
        case "chamfer", "fillet":
            let amountKey: WireKey = type == "fillet" ? "radius" : "distance"
            try body.requireKeys(type == "chamfer" ? Self.chamferKeys : Self.filletKeys)
            let amount: Double = try body.get(amountKey)
            guard ModelLimits.positiveLength.contains(amount) else { throw SketchError.invalid("Invalid \(type) \(amountKey.stringValue).") }
            requiresExplicitTangentEdges = body.contains("explicitTangentEdges")
            if requiresExplicitTangentEdges, try !(body.get("explicitTangentEdges") as Bool) {
                throw SketchError.invalid("The explicit tangent edge marker must be true.")
            }
            if type == "fillet", body.contains("cornerArms") {
                guard requiresExplicitTangentEdges, !Self.variableFilletKeys.contains(where: body.contains) else {
                    throw SketchError.invalid("Use three separate edges without variable fillet stations.")
                }
                parameters = .cornerFillet(try .init(radius: amount, arms: body.get("cornerArms")))
                break
            }
            if type == "fillet", Self.variableFilletKeys.contains(where: body.contains) {
                let end: Double = try body.get("endRadius"), startKey: String = try body.get("startVertexKey"), endKey: String = try body.get("endVertexKey")
                if let stations: [VariableFilletParameters.Middle] = try body.getPresent("stations") {
                    guard !stations.isEmpty, !body.contains("middleRadius"), !body.contains("middlePercent") else {
                        throw SketchError.invalid("Use a nonempty station list or a single middle radius.")
                    }
                    parameters = .variableFillet(try .init(startRadius: amount, endRadius: end, startVertexKey: startKey, endVertexKey: endKey, stations: stations))
                } else {
                    parameters = .variableFillet(try .init(startRadius: amount, endRadius: end, startVertexKey: startKey, endVertexKey: endKey,
                                                           middleRadius: body.getPresent("middleRadius"), middlePercent: body.getPresent("middlePercent")))
                }
                break
            }
            switch (body.contains("otherDistance"), body.contains("angle")) {
            case (true, true): throw SketchError.invalid("Choose either a second chamfer distance or a chamfer angle.")
            case (true, false):
                guard requiresExplicitTangentEdges else { throw SketchError.invalid("A two-distance chamfer requires explicit tangent edges.") }
                parameters = .twoDistanceChamfer(try .init(distance: amount, otherDistance: body.get("otherDistance")))
            case (false, true):
                guard requiresExplicitTangentEdges else { throw SketchError.invalid("A distance-and-angle chamfer requires explicit tangent edges.") }
                parameters = .distanceAngleChamfer(try .init(distance: amount, angle: body.get("angle")))
            case (false, false): parameters = type == "fillet" ? .fillet(amount) : .chamfer(amount)
            }
        case "importSTEP":
            try body.requireKeys(Self.importSTEPKeys)
            assemblySource = try body.getPresent("assemblySource")
            parameters = .importSTEP(try body.get("sourceName"), try body.get("solids"))
        default: throw SketchError.invalid("Unsupported feature type in version 1 package.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: WireKey.self)
        try o.encode(id, forKey: "id"); try o.encode(name, forKey: "name"); try o.encode(enabled, forKey: "enabled")
        try o.encode(inputs, forKey: "inputs"); try o.encode(outputs, forKey: "outputs")
        try o.encodeIfPresent(contextAnchor, forKey: "contextAnchor")
        try o.encodeIfPresent(instanceFamily, forKey: "instanceFamily")
        try o.encodeIfPresent(componentID, forKey: "componentId"); try o.encodeIfNonEmpty(expressions, forKey: "expressions")
        func payload<T: Encodable>(_ type: String, _ value: T) throws { try o.encode(type, forKey: "type"); try o.encode(value, forKey: "parameters") }
        func nested(_ type: String, _ write: (inout KeyedEncodingContainer<WireKey>) throws -> Void) throws {
            try o.encode(type, forKey: "type"); var body = o.nestedContainer(keyedBy: WireKey.self, forKey: "parameters"); try write(&body)
        }
        switch parameters {
        case .sketch(let p): try payload("sketch", p); case .extrude(let p): try payload("extrude", p)
        case .revolve(let p): try payload("revolve", p); case .sweep(let p): try payload("sweep", p)
        case .hole(let p): try payload("hole", p); case .repeatFeature(let p): try payload("repeatFeature", p)
        case .thread(let p): try payload("thread", p); case .sheetMetal(let p): try payload("sheetMetal", p)
        case .spurGear(let p): try payload("spurGear", p); case .gearRack(let p): try payload("gearRack", p)
        case .spatial(let p): try payload("spatial", p); case .helicalCoil(let p): try payload("helicalCoil", p)
        case .socketHeadFastener(let p): try payload("socketHeadFastener", p); case .leadScrew(let p): try payload("leadScrew", p)
        case .matchingNut(let p): try payload("matchingNut", p); case .shell(let p): try payload("shell", p)
        case .localFace(let p): try payload("localFace", p); case .draft(let p): try payload("draft", p)
        case .transform(let p): try payload("transform", p); case .bodyScale(let p): try payload("bodyScale", p)
        case .pathPattern(let p): try payload("pathPattern", p); case .pointPattern(let p): try payload("pointPattern", p)
        case .bodyPattern(let p): try payload("bodyPattern", p); case .bodyMirror(let p): try payload("bodyMirror", p)
        case .bodySplit(let p): try payload("bodySplit", p); case .bodyInstance(let p): try payload("bodyInstance", p)
        case .fittedPart(let p): try payload("fittedPart", p)
        case .loft, .hollowLoft:
            try nested("loft") { try $0.encodeIfPresent(parameters.loftWallThickness, forKey: "wallThickness") }
        case .loftOnBody(let p):
            try nested("loft") { try $0.encode(p.mode, forKey: "mode"); try $0.encodeIfPresent(p.wallThickness, forKey: "wallThickness") }
        case .boolean(let operation, let keepTool, let partition):
            try nested("boolean") {
                try $0.encode(operation, forKey: "operation")
                try $0.encodeIfTrue(keepTool, forKey: "keepTool")
                try $0.encodeIfTrue(partition, forKey: "partition")
            }
        case .fillet(let amount), .chamfer(let amount):
            let isFillet = if case .fillet = parameters { true } else { false }
            try nested(isFillet ? "fillet" : "chamfer") {
                try $0.encode(amount, forKey: isFillet ? "radius" : "distance")
                try $0.encodeIfTrue(requiresExplicitTangentEdges, forKey: "explicitTangentEdges")
            }
        case .twoDistanceChamfer(let c):
            try nested("chamfer") { try $0.encode(c.distance, forKey: "distance"); try $0.encode(c.otherDistance, forKey: "otherDistance"); try $0.encode(true, forKey: "explicitTangentEdges") }
        case .distanceAngleChamfer(let c):
            try nested("chamfer") { try $0.encode(c.distance, forKey: "distance"); try $0.encode(c.angle, forKey: "angle"); try $0.encode(true, forKey: "explicitTangentEdges") }
        case .cornerFillet(let f):
            try nested("fillet") {
                try $0.encode(f.radius, forKey: "radius")
                try $0.encode(f.arms, forKey: "cornerArms")
                try $0.encode(true, forKey: "explicitTangentEdges")
            }
        case .variableFillet(let f):
            try nested("fillet") {
                try $0.encode(f.startRadius, forKey: "radius"); try $0.encode(f.endRadius, forKey: "endRadius")
                if f.stations.count > 1 { try $0.encode(f.stations, forKey: "stations") }
                else if let middle = f.middle { try $0.encode(middle.radius, forKey: "middleRadius"); try $0.encode(middle.percent, forKey: "middlePercent") }
                try $0.encode(f.startVertexKey, forKey: "startVertexKey"); try $0.encode(f.endVertexKey, forKey: "endVertexKey")
                try $0.encodeIfTrue(requiresExplicitTangentEdges, forKey: "explicitTangentEdges")
            }
        case .importSTEP(let name, let parts):
            try nested("importSTEP") { try $0.encode(name, forKey: "sourceName"); try $0.encode(parts, forKey: "solids"); try $0.encodeIfPresent(assemblySource, forKey: "assemblySource") }
        }
    }
}

/// A six-digit sRGB color shared by custom materials and Studio backdrops.
public struct OpaqueSRGB: Hashable, Codable, Sendable {
    public let red, green, blue: UInt8
    public init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) { self.red = red; self.green = green; self.blue = blue }

    public init(hex: String) throws {
        guard hex.utf8.count == 7, hex.first == "#", hex.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let bits = UInt32(hex.dropFirst(), radix: 16) else {
            throw SketchError.invalid("Enter a color such as #E85D28.")
        }
        self.init(UInt8(bits >> 16), UInt8((bits >> 8) & 255), UInt8(bits & 255))
    }

    public var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    public var rgb: SIMD3<Float> { SIMD3(Float(red), Float(green), Float(blue)) / 255 }
    public init(from decoder: Decoder) throws { try self.init(hex: decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws { var value = encoder.singleValueContainer(); try value.encode(hex) }
}

public struct BodyFinish: Hashable, Codable, Sendable {
    /// Opaque sRGB in #RRGGBB form. Material response is independent of color.
    private let color: OpaqueSRGB
    public var hex: String { color.hex }
    public let metallic, roughness: Double
    public enum Texture: String, Codable, CaseIterable, Sendable {
        case brushed, turned, textured, oxidized, anodized, polished, metallicFlake, twill, milled, pearl
        case leather, wood, rubber, enamel, ceramic
        case satin, hairline, guilloche, glaze, lacquer

        public var directional: Bool {
            switch self {
            case .twill, .milled, .wood, .satin, .hairline, .lacquer: true
            default: false
            }
        }
    }
    public let texture: Texture?
    public let grainScale, grainAngleDegrees, opacity, reflectivity: Double?
    private enum CodingKeys: String, CodingKey { case color = "hex", metallic, roughness, texture, grainScale, grainAngleDegrees, opacity, reflectivity }

    public init(hex: String, metallic: Double, roughness: Double,
                texture: Texture? = nil, grainScale: Double? = nil, grainAngleDegrees: Double? = nil,
                opacity: Double? = nil, reflectivity: Double? = nil) throws {
        guard (0.01...1).contains(opacity ?? 1), (0...1).contains(reflectivity ?? 1) else {
            throw SketchError.invalid("Use opacity from 0.01 to 1 and reflectivity from 0 to 1.")
        }
        self.opacity = opacity
        self.reflectivity = reflectivity
        if let angle = grainAngleDegrees, texture?.directional != true || !(-180...180).contains(angle) {
            throw SketchError.invalid("Use a grain direction from −180° to 180° for directional textures.")
        }
        if let grainScale, texture == nil || !(0.25...8).contains(grainScale) {
            throw SketchError.invalid("Choose a surface texture and a grain scale from 0.25 to 8.")
        }
        let color = try OpaqueSRGB(hex: hex)
        guard (0...1).contains(metallic), (0.01...1).contains(roughness) else {
            throw SketchError.invalid("Use metallic from 0 to 1 and roughness from 0.01 to 1.")
        }
        self.color = color; self.metallic = metallic; self.roughness = roughness
        self.texture = texture; self.grainScale = grainScale; self.grainAngleDegrees = grainAngleDegrees
    }

    private static let allowedKeys: Set<String> = ["hex", "metallic", "roughness", "texture", "grainScale", "grainAngleDegrees", "opacity", "reflectivity"]

    public init(from decoder: Decoder) throws {
        let values = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(hex: values.get("hex"), metallic: values.get("metallic"), roughness: values.get("roughness"),
                      texture: values.getPresent("texture"), grainScale: values.getPresent("grainScale"),
                      grainAngleDegrees: values.getPresent("grainAngleDegrees"),
                      opacity: values.getPresent("opacity"), reflectivity: values.getPresent("reflectivity"))
    }

    public var rgb: SIMD3<Float> { color.rgb }
}

public enum BodyAppearancePreset: Hashable, Codable, Sendable {
    case `default`, plastic, steel, aluminum
    case brushedAluminum, polishedSteel, anodizedBlue, brass, copper, castIron, rubber
    case brushedTitanium, satinBronze, polishedGold, anodizedBlack, anodizedRed, ceramicIvory, racingEnamel, texturedNylon
    case turnedAluminum, turnedSteel, turnedBrass
    case cobaltMetallic, garnetMetallic, pearlWhite
    case glass, acrylic, knurledSteel, knurledBrass, groundSteel, amberGrease, frostedGlass
    case oilFilm, wornSteel, flyCutAluminum, engravedBrass
    case carbonTwill, slickRubber, anodizedTitanium, forgedMagnesium, auroraPearl, milledAluminum, rossoMetallic
    case walnut, oak, agedBrass, leather, wovenLinen
    case mahogany, marineVarnish, polishedChrome, stitchedLeather, brushedBronze, blackLeather
    case satinSteel, hairlineSilver, engineTurnedGold, emeraldGlaze, midnightGlaze, pianoWalnut
    case custom(BodyFinish)

    // Keep the existing strings for the fixed palette. Custom finishes
    // travel with the body and need no external palette.
    public static let allCases: [Self] = [
        .default, .plastic, .steel, .aluminum, .brushedAluminum, .polishedSteel, .anodizedBlue, .brass, .copper, .castIron, .rubber,
        .brushedTitanium, .satinBronze, .polishedGold, .anodizedBlack, .anodizedRed, .ceramicIvory, .racingEnamel, .texturedNylon,
        .turnedAluminum, .turnedSteel, .turnedBrass,
        .cobaltMetallic, .garnetMetallic, .pearlWhite,
        .glass, .acrylic, .knurledSteel, .knurledBrass, .groundSteel, .amberGrease, .frostedGlass,
        .oilFilm, .wornSteel, .flyCutAluminum, .engravedBrass,
        .carbonTwill, .slickRubber, .anodizedTitanium, .forgedMagnesium, .auroraPearl, .milledAluminum, .rossoMetallic,
        .walnut, .oak, .agedBrass, .leather, .wovenLinen,
        .mahogany, .marineVarnish, .polishedChrome, .stitchedLeather, .brushedBronze, .blackLeather,
        .satinSteel, .hairlineSilver, .engineTurnedGold, .emeraldGlaze, .midnightGlaze, .pianoWalnut
    ]

        public var rawValue: String {
            switch self {
            case .default: "default"; case .plastic: "plastic"; case .steel: "steel"; case .aluminum: "aluminum"
            case .brushedAluminum: "brushedAluminum"; case .polishedSteel: "polishedSteel"; case .anodizedBlue: "anodizedBlue"
            case .brass: "brass"; case .copper: "copper"; case .castIron: "castIron"; case .rubber: "rubber"
            case .brushedTitanium: "brushedTitanium"; case .satinBronze: "satinBronze"; case .polishedGold: "polishedGold"
            case .anodizedBlack: "anodizedBlack"; case .anodizedRed: "anodizedRed"; case .ceramicIvory: "ceramicIvory"
            case .racingEnamel: "racingEnamel"; case .texturedNylon: "texturedNylon"; case .turnedAluminum: "turnedAluminum"
            case .turnedSteel: "turnedSteel"; case .turnedBrass: "turnedBrass"; case .cobaltMetallic: "cobaltMetallic"
            case .garnetMetallic: "garnetMetallic"; case .pearlWhite: "pearlWhite"; case .glass: "glass"
            case .acrylic: "acrylic"; case .knurledSteel: "knurledSteel"; case .knurledBrass: "knurledBrass"
            case .groundSteel: "groundSteel"; case .amberGrease: "amberGrease"; case .frostedGlass: "frostedGlass"
            case .oilFilm: "oilFilm"; case .wornSteel: "wornSteel"; case .flyCutAluminum: "flyCutAluminum"
            case .engravedBrass: "engravedBrass"; case .carbonTwill: "carbonTwill"; case .slickRubber: "slickRubber"
            case .anodizedTitanium: "anodizedTitanium"; case .forgedMagnesium: "forgedMagnesium"; case .auroraPearl: "auroraPearl"
            case .milledAluminum: "milledAluminum"; case .rossoMetallic: "rossoMetallic"; case .mahogany: "mahogany"
            case .marineVarnish: "marineVarnish"; case .polishedChrome: "polishedChrome"; case .stitchedLeather: "stitchedLeather"
            case .blackLeather: "blackLeather"; case .brushedBronze: "brushedBronze"; case .walnut: "walnut"; case .oak: "oak"
            case .satinSteel: "satinSteel"; case .hairlineSilver: "hairlineSilver"; case .engineTurnedGold: "engineTurnedGold"
            case .emeraldGlaze: "emeraldGlaze"; case .midnightGlaze: "midnightGlaze"; case .pianoWalnut: "pianoWalnut"
            case .agedBrass: "agedBrass"; case .leather: "leather"; case .wovenLinen: "wovenLinen"; case .custom: "custom"
            }
        }

    private static let presetsByName: [String: Self] = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) })

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let name = try? value.decode(String.self) {
            guard let preset = Self.presetsByName[name] else {
                throw SketchError.invalid("Choose a known appearance or supply a custom finish.")
            }
            self = preset
        } else { self = .custom(try value.decode(BodyFinish.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        if case .custom(let finish) = self { try value.encode(finish) }
        else { try value.encode(rawValue) }
    }
}

public struct BodyRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: CADID
    public var name: String
    public var visible: Bool
    public var appearance: BodyAppearancePreset
    /// Persistent references survive retessellation. Never substitute an ordinal for a missing face.
    public var faceFinishes: [String: BodyAppearancePreset] = [:]
    public func validateFaceFinishes() throws {
        guard faceFinishes.count <= 512,
              faceFinishes.keys.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 && !$0.contains(where: \.isNewline) }) else {
            throw SketchError.invalid("Use at most 512 named face finishes per body.")
        }
        for value in faceFinishes.values {
            switch value {
            case .glass, .acrylic, .frostedGlass, .amberGrease:
                throw SketchError.invalid("Apply a transparent finish to a whole body.")
            case .custom(let finish) where (finish.opacity ?? 1) < 1:
                throw SketchError.invalid("Apply opacity to a whole body.")
            default: break
            }
        }
    }
    /// Physical density is independent of the visual finish. Absent means unassigned.
    public var densityKgM3: Double?
    public var procurement: PartProcurement?

    public init(id: CADID, name: String, visible: Bool = true, appearance: BodyAppearancePreset = .default,
                densityKgM3: Double? = nil, procurement: PartProcurement? = nil) {
        self.procurement = procurement
        self.id = id; self.name = name; self.visible = visible; self.appearance = appearance
        self.densityKgM3 = densityKgM3
    }

    public static func validateDensity(_ densityKgM3: Double?) throws {
        if let densityKgM3, !densityKgM3.isFinite || densityKgM3 <= 0 {
            throw SketchError.invalid("Enter a positive, finite density in kg/m³.")
        }
    }

    private static let allowedKeys: Set<String> = ["id", "name", "visible", "appearance", "densityKgM3", "faceFinishes", "procurement"]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        self.init(id: try o.get("id"), name: try o.get("name"), visible: try o.get("visible"),
                  appearance: try o.get("appearance", default: .default), densityKgM3: try o.getPresent("densityKgM3"))
        procurement = try o.getPresent("procurement")
        faceFinishes = try o.get("faceFinishes", default: [:])
        try validateFaceFinishes()
        try Self.validateDensity(densityKgM3)
    }

    public func encode(to encoder: Encoder) throws {
        try validateFaceFinishes()
        try Self.validateDensity(densityKgM3)
        var o = encoder.container(keyedBy: WireKey.self)
        try procurement?.validate()
        try o.encodeIfPresent(procurement, forKey: "procurement")
        if !faceFinishes.isEmpty { try o.encode(faceFinishes, forKey: "faceFinishes") }
        try o.encode(id, forKey: "id"); try o.encode(name, forKey: "name"); try o.encode(visible, forKey: "visible")
        try o.encodeIfNotDefault(appearance, default: .default, forKey: "appearance")
        try o.encodeIfPresent(densityKgM3, forKey: "densityKgM3")
    }
}

public enum LengthUnit: String, CaseIterable, Codable, Sendable {
    case mm, cm, m, inch = "in"
    public var multiplier: Double {
        switch self { case .mm: 1; case .cm: 10; case .m: 1000; case .inch: 25.4 }
    }
}

enum ModelLimits {
    static let positiveLength = 0.001...100_000.0
    static let positiveDiameter = 0.002...100_000.0
    static let signedOffset = -100_000.0...100_000.0
    static let sweepAngle = 1e-6...(2 * Double.pi)
    static let signedFullTurn = (-2 * Double.pi)...(2 * Double.pi)
    static let openStraightAngle = 1e-6...(Double.pi - 1e-6)

    static func validateEndOffset(_ offset: Double) throws {
        try requireInRange(offset, signedOffset, "Enter an end offset from −100,000 to 100,000 mm.", fields: .endOffset)
    }
}

@discardableResult
func requireInRange(_ value: Double, _ range: ClosedRange<Double>, _ message: String,
                    fields: ModelInputError.Field...) throws -> Double {
    guard range.contains(value) else { throw ModelInputError(message, fields: fields) }
    return value
}

extension Decoder {
    func wireContainer(requiring allowed: Set<String>) throws -> KeyedDecodingContainer<WireKey> {
        let object = try container(keyedBy: WireKey.self)
        try object.requireKeys(allowed)
        return object
    }
}

extension KeyedDecodingContainer where Key == WireKey {
    func get<T: Decodable>(_ key: WireKey) throws -> T { try decode(T.self, forKey: key) }
    func get<T: Decodable>(_ key: WireKey, default fallback: T) throws -> T { try getPresent(key) ?? fallback }
    func getIfPresent<T: Decodable>(_ key: WireKey) throws -> T? { try decodeIfPresent(T.self, forKey: key) }
    func getIfPresent<T: Decodable>(_ key: WireKey, default fallback: T) throws -> T { try getIfPresent(key) ?? fallback }
    func getPresent<T: Decodable>(_ key: WireKey) throws -> T? { contains(key) ? try decode(T.self, forKey: key) : nil }
    func getVector3(_ key: WireKey, message: String) throws -> SIMD3<Double> {
        let coords: [Double] = try get(key)
        guard coords.count == 3 else { throw SketchError.invalid(message) }
        return SIMD3(coords[0], coords[1], coords[2])
    }
}

extension KeyedEncodingContainer {
    mutating func encodeIfNotDefault<T: Encodable & Equatable>(_ value: T, default defaultValue: T, forKey key: Key) throws {
        if value != defaultValue { try encode(value, forKey: key) }
    }
    mutating func encodeIfNonEmpty<T: Encodable & Collection>(_ value: T, forKey key: Key) throws {
        if !value.isEmpty { try encode(value, forKey: key) }
    }
    mutating func encodeIfTrue(_ value: Bool, forKey key: Key) throws {
        if value { try encode(true, forKey: key) }
    }
}

extension StringProtocol {
    var isLowercaseUUID: Bool {
        let text = String(self)
        return UUID(uuidString: text)?.uuidString.lowercased() == text
    }
    var isLowercaseSHA256Hex: Bool {
        utf8.count == 64 && utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

public extension String {
    var isProvenanceKey: Bool { !isEmpty && utf8.count <= 256 && utf8.allSatisfy { (0x21...0x7E).contains($0) } }
}
