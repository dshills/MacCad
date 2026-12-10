import Foundation
import MacCadSketch
import simd

public enum DatumPlane: String, CaseIterable, Codable, Sendable { case xy = "XY", xz = "XZ", yz = "YZ" }

public enum SketchPathEndpoint: String, CaseIterable, Codable, Sendable {
    case start, end, quarterTurn, halfTurn, threeQuarterTurn, customAngle, distanceFromStart, distanceFromEnd

    public var usesPathDistance: Bool { self == .distanceFromStart || self == .distanceFromEnd }

    public static func supportedPositions(for curve: Curve) -> [Self] {
        if case .circle = curve { return [.start, .quarterTurn, .halfTurn, .threeQuarterTurn, .customAngle] }
        return [.start, .end, .distanceFromStart, .distanceFromEnd]
    }

    fileprivate var circleRadial: Point2? {
        switch self {
        case .start: return Point2(1, 0)
        case .quarterTurn: return Point2(0, 1)
        case .halfTurn: return Point2(-1, 0)
        case .threeQuarterTurn: return Point2(0, -1)
        case .end, .customAngle, .distanceFromStart, .distanceFromEnd: return nil
        }
    }
}

public struct SketchFrame: Codable, Equatable, Sendable {
    public let origin: SIMD3<Double>
    public let xDirection: SIMD3<Double>
    public let yDirection: SIMD3<Double>
    public var normal: SIMD3<Double> { simd_cross(xDirection, yDirection) }

    public init(origin: SIMD3<Double>, xDirection: SIMD3<Double>, yDirection: SIMD3<Double>) {
        self.origin = origin; self.xDirection = xDirection; self.yDirection = yDirection
    }

    public init(_ plane: DatumPlane) {
        self.init(origin: .zero, xDirection: plane == .yz ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0),
                  yDirection: plane == .xy ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1))
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["origin", "xDirection", "yDirection"])
        self.init(origin: try object.decode(SIMD3<Double>.self, forKey: "origin"),
                  xDirection: try object.decode(SIMD3<Double>.self, forKey: "xDirection"),
                  yDirection: try object.decode(SIMD3<Double>.self, forKey: "yDirection"))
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
        let oldOrigin = previous?.origin ?? .zero
        let projectedOrigin = oldOrigin - simd_dot(oldOrigin - origin, direction) * direction
        guard validOrigin(projectedOrigin) else {
            throw GeometryFailure(.reference, "The projected sketch frame is outside the supported coordinate range.")
        }
        func project(_ vector: SIMD3<Double>) -> SIMD3<Double> { vector - simd_dot(vector, direction) * direction }
        var x = project(previous?.xDirection ?? SIMD3(1, 0, 0))
        if previous == nil && simd_length(x) < 1e-6 { x = project(SIMD3(0, 1, 0)) }
        guard simd_length(x) >= 1e-6 else { throw GeometryFailure(.reference, "The sketch frame no longer fits the support face.") }
        x = simd_normalize(x)
        return SketchFrame(origin: projectedOrigin, xDirection: x, yDirection: simd_cross(direction, x))
    }

    /// The second point sets positive local X and the third lies on the positive local Y side.
    public static func throughVertices(origin: SIMD3<Double>, xDirection: SIMD3<Double>,
                                       planeSide: SIMD3<Double>) throws -> SketchFrame {
        guard validOrigin(origin) else {
            throw GeometryFailure(.reference, "The origin vertex is outside the supported sketch frame range.",
                                  fields: .vertices, inputIndex: 0)
        }
        let tolerance = SketchSolver.linearTolerance
        let baseline = xDirection - origin
        let baselineLength = simd_length(baseline)
        guard baselineLength.isFinite, baselineLength > tolerance else {
            throw GeometryFailure(.reference, "Choose an X direction vertex distinct from the origin.",
                                  fields: .vertices, inputIndex: 1)
        }
        let x = baseline / baselineLength
        let normal = simd_cross(x, planeSide - origin)
        let perpendicularDistance = simd_length(normal)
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
        let invalid = GeometryFailure(.reference, "Choose a usable position on the path.", fields: .support)
        if endpoint.usesPathDistance {
            guard let pathDistance, circleAngle == nil else {
                throw GeometryFailure(.reference, "Enter a distance along the open path segment.", fields: .pathDistance)
            }
            let segment = try pathSegment(curve, at: endpoint, distance: pathDistance)
            do {
                return try perpendicularToPath(segment, at: endpoint == .distanceFromStart ? .start : .end, in: path)
            } catch let failure as GeometryFailure {
                throw GeometryFailure(.reference, failure.message, fields: .pathDistance)
            }
        }
        guard pathDistance == nil, endpoint == .customAngle || circleAngle == nil,
              curve.isValid(in: .planarFace) else { throw invalid }
        let point: Point2
        let tangent: Point2
        if case .circle(let center, let radius) = curve {
            let radial: Point2
            if endpoint == .customAngle {
                guard let circleAngle else { throw invalid }
                try SketchParameters.validatePathAngle(circleAngle)
                // Keep custom cardinal angles coincident with the exact presets.
                let angle = circleAngle.remainder(dividingBy: 2 * .pi)
                switch angle {
                case 0: radial = Point2(1, 0)
                case .pi / 2: radial = Point2(0, 1)
                case .pi, -.pi: radial = Point2(-1, 0)
                case -.pi / 2: radial = Point2(0, -1)
                default: radial = Point2(cos(angle), sin(angle))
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
            case .line(let start, let end):
                tangent = travel * (end - start)
            case .arc(_, _, let start, let sweep):
                let angle = endpoint == .start ? start : start + sweep
                tangent = travel * (sweep > 0 ? 1 : -1) * Point2(-sin(angle), cos(angle))
            case .spline(let start, let first, let second, let end):
                // The first distinct pole gives the limiting direction at a stationary endpoint.
                let poles = endpoint == .start ? [first, second, end] : [second, first, start]
                guard let next = poles.first(where: { $0 != point }) else { throw invalid }
                let direction = next - point
                tangent = direction / max(abs(direction.x), abs(direction.y))
            case .circle:
                throw invalid
            }
        }
        let origin = path.world(point)
        let pathNormal = path.normal
        let direction = tangent.x * path.xDirection + tangent.y * path.yDirection
        let pathNormalLength = simd_length(pathNormal)
        let directionLength = simd_length(direction)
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
        }
    }

    /// Keep the remaining span toward the opposite endpoint, with the curve's authored traversal intact.
    public static func pathSegment(_ curve: Curve, at position: SketchPathEndpoint, distance: Double) throws -> Curve {
        guard position.usesPathDistance, curve.kind != .circle else {
            throw GeometryFailure(.reference, "Choose an open line, arc, or spline for a distance station.", fields: .pathDistance)
        }
        try SketchParameters.validatePathDistance(distance)
        let length = try pathLength(curve)
        let lengthRoundoff = 4 * max(length.ulp, distance.ulp)
        guard length - distance + lengthRoundoff >= SketchParameters.pathDistanceRange.lowerBound else {
            throw GeometryFailure(.reference, "Leave at least 0.001 mm between the station and the opposite endpoint.",
                                  fields: .pathDistance)
        }
        let fromStart = position == .distanceFromStart
        let traveled = fromStart ? distance : length - distance
        let result: Curve
        switch curve {
        case .line(let start, let end):
            let station = start + (end - start) * (traveled / length)
            result = fromStart ? .line(station, end) : .line(start, station)
        case .arc(let center, let radius, let start, let sweep):
            let walkedAngle = (sweep > 0 ? 1.0 : -1.0) * (traveled / radius)
            if fromStart {
                result = .arc(center: center, radius: radius, startAngle: Curve.positiveAngle(start + walkedAngle),
                              sweep: sweep - walkedAngle)
            } else {
                result = .arc(center: center, radius: radius, startAngle: start, sweep: walkedAngle)
            }
        case .spline(let start, let first, let second, let end):
            let cubic = CubicPathStation(start: start, first: first, second: second, end: end)
            let parameter = try cubic.parameter(at: traveled, totalLength: length)
            result = cubic.segment(at: parameter, keepingEnd: fromStart)
        case .circle:
            throw GeometryFailure(.reference, "Choose an open line, arc, or spline for a distance station.", fields: .pathDistance)
        }
        guard result.isValid(in: .planarFace) else {
            throw GeometryFailure(.reference, "The remaining path segment collapses at this distance.", fields: .pathDistance)
        }
        return result
    }

    public func world(_ p: Point2) -> SIMD3<Double> { origin + p.x * xDirection + p.y * yDirection }

    public func offsetAlongNormal(by distance: Double) -> SketchFrame {
        guard distance != 0 else { return self }
        return SketchFrame(origin: origin + distance * normal, xDirection: xDirection, yDirection: yDirection)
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
        let projected = xDirection - simd_dot(xDirection, normal) * normal
        let x = simd_length(projected) >= 1e-6 ? simd_normalize(projected) : replacement.xDirection
        let origin = self.origin - simd_dot(self.origin - replacement.origin, normal) * normal
        guard Self.validOrigin(origin) else {
            throw GeometryFailure(.reference, "The projected sketch frame is outside the supported coordinate range.")
        }
        return SketchFrame(origin: origin, xDirection: x, yDirection: simd_cross(normal, x))
    }

    fileprivate static func validOrigin(_ value: SIMD3<Double>) -> Bool {
        [value.x, value.y, value.z].allSatisfy { abs($0) <= SketchCoordinateSpace.faceFrameOriginLimit }
    }
}

private struct CubicPathStation {
    let start: Point2
    let first: Point2
    let second: Point2
    let end: Point2

    private var firstVelocity: Point2 { 3 * (first - start) }
    private var middleVelocity: Point2 { 3 * (second - first) }
    private var lastVelocity: Point2 { 3 * (end - second) }

    private func speed(at t: Double) -> Double {
        let r = 1 - t
        let velocity = (r * r) * firstVelocity + (2 * r * t) * middleVelocity + (t * t) * lastVelocity
        return simd_length(velocity)
    }

    private func accuracy(for length: Double) -> Double { max(1e-9, abs(length) * 1e-13) }

    func length(to parameter: Double) throws -> Double {
        func integrate(_ a: Double, _ b: Double, _ fa: Double, _ fm: Double, _ fb: Double,
                       _ estimate: Double, _ tolerance: Double, _ depth: Int) throws -> Double {
            let middle = (a + b) / 2
            let leftSpeed = speed(at: (a + middle) / 2)
            let rightSpeed = speed(at: (middle + b) / 2)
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
        let a = speed(at: 0)
        let m = speed(at: parameter / 2)
        let b = speed(at: parameter)
        let estimate = parameter * (a + 4 * m + b) / 6
        // A non-dyadic stationary point can need deeper subdivision near the speed cusp.
        return try integrate(0, parameter, a, m, b, estimate, accuracy(for: estimate), 48)
    }

    func parameter(at distance: Double, totalLength: Double) throws -> Double {
        let tolerance = accuracy(for: totalLength)
        var low = 0.0
        var high = 1.0
        var parameter = distance / totalLength
        for _ in 0..<52 {
            try Task.checkCancellation()
            let error = try length(to: parameter) - distance
            if abs(error) <= tolerance { break }
            if error < 0 { low = parameter } else { high = parameter }
            parameter = (low + high) / 2
        }
        // At a cusp the arc-length inversion can round to either side of the stationary point.
        let acceleration = 2 * max(simd_distance(firstVelocity, middleVelocity),
                                   simd_distance(middleVelocity, lastVelocity))
        let resolvableSpeed = max(SketchSolver.linearTolerance, sqrt(8 * tolerance * acceleration))
        guard speed(at: parameter) > resolvableSpeed else {
            throw GeometryFailure(.reference, "The spline has no usable tangent at this distance.", fields: .pathDistance)
        }
        return parameter
    }

    func segment(at t: Double, keepingEnd: Bool) -> Curve {
        func interpolate(_ a: Point2, _ b: Point2) -> Point2 { a + (b - a) * t }
        let a = interpolate(start, first)
        let b = interpolate(first, second)
        let c = interpolate(second, end)
        let left = interpolate(a, b)
        let right = interpolate(b, c)
        let station = interpolate(left, right)
        return keepingEnd ? .spline(start: station, control1: right, control2: c, end: end)
            : .spline(start: start, control1: a, control2: left, end: station)
    }
}

public struct SketchHinge: Equatable, Sendable {
    public let start: SIMD3<Double>
    public let end: SIMD3<Double>
    public let normal: SIMD3<Double>

    public init(start: SIMD3<Double>, end: SIMD3<Double>, normal: SIMD3<Double>) {
        self.start = start
        self.end = end
        self.normal = normal
    }

    /// Rotate the face frame around the directed edge by a signed angle in radians.
    public func frame(angle: Double) throws -> SketchFrame {
        try SketchParameters.validatePlaneAngle(angle)
        let axis = end - start
        let length = simd_length(axis)
        guard SketchFrame.validOrigin(start), SketchFrame.validOrigin(end), length > 0 else {
            throw GeometryFailure(.reference, "Choose a usable straight hinge edge.", fields: .edges)
        }
        let x = axis / length
        let normalLength = simd_length(normal)
        guard normalLength.isFinite, normalLength > 0 else {
            throw GeometryFailure(.reference, "The support face does not define a usable normal.", fields: .support)
        }
        let unit = normal / normalLength
        guard abs(simd_dot(unit, x)) <= sin(SketchSolver.angularTolerance) else {
            throw GeometryFailure(.reference, "Choose an edge that lies on the planar support.", fields: .edges)
        }
        let y = simd_normalize(simd_cross(unit, x))
        let turnedY = cos(angle) * y + sin(angle) * simd_cross(x, y)
        return SketchFrame(origin: start, xDirection: x, yDirection: turnedY)
    }
}

public enum SketchProjection {
    public static func curve(_ edge: GeometryService.ProjectableEdge, in frame: SketchFrame,
                             coordinateSpace: SketchCoordinateSpace) throws -> Curve {
        switch edge {
        case .line(let start, let end):
            return try curve(start: start, end: end, in: frame, coordinateSpace: coordinateSpace)
        case .spline(let start, let control1, let control2, let end):
            let a = localVector(start - frame.origin, in: frame)
            let b = localVector(control1 - frame.origin, in: frame)
            let c = localVector(control2 - frame.origin, in: frame)
            let d = localVector(end - frame.origin, in: frame)
            guard [a, b, c, d].allSatisfy(coordinateSpace.contains) else {
                throw GeometryFailure(.reference, "A projected spline control point falls outside this sketch's coordinate range.",
                                      fields: .edges)
            }
            let projected = Curve.spline(start: a, control1: b, control2: c, end: d)
            guard projected.isValid(in: coordinateSpace) else {
                throw GeometryFailure(.reference, "The projected spline endpoints must stay at least 0.001 mm apart.",
                                      fields: .edges)
            }
            return projected
        case .circle(let center, let normal, let startDirection, let radius, let sweep, let closed):
            let sourceLength = simd_length(normal)
            let frameLength = simd_length(frame.normal)
            guard sourceLength.isFinite, sourceLength > 0, frameLength.isFinite, frameLength > 0 else {
                throw GeometryFailure(.reference, "The circular edge has no usable projection plane.", fields: .edges)
            }
            let sourceNormal = normal / sourceLength
            let sketchNormal = frame.normal / frameLength
            guard simd_length(simd_cross(sourceNormal, sketchNormal)) <= sin(SketchSolver.angularTolerance) else {
                throw GeometryFailure(.reference, "Choose a circular edge in a plane parallel to this sketch.",
                                      fields: .edges)
            }
            let localCenter = localVector(center - frame.origin, in: frame)
            guard coordinateSpace.contains(localCenter) else {
                throw GeometryFailure(.reference, "The projected center falls outside this sketch's coordinate range.",
                                      fields: .edges)
            }
            guard Curve.supportedRadiusRange.contains(radius) else {
                throw GeometryFailure(.reference, "The circular edge's radius is outside the supported sketch range.",
                                      fields: .edges)
            }
            if closed { return .circle(center: localCenter, radius: radius) }
            let localStart = localVector(startDirection, in: frame)
            let direction = simd_dot(sourceNormal, sketchNormal) < 0 ? -1.0 : 1.0
            let projected = Curve.arc(center: localCenter, radius: radius,
                                      startAngle: Curve.positiveAngle(atan2(localStart.y, localStart.x)),
                                      sweep: sweep * direction)
            guard localStart.x.isFinite, localStart.y.isFinite, simd_length(localStart) > 0,
                  projected.isValid(in: coordinateSpace) else {
                throw GeometryFailure(.reference, "The circular edge has no usable arc trim.", fields: .edges)
            }
            return projected
        }
    }

    public static func curve(start: SIMD3<Double>, end: SIMD3<Double>, in frame: SketchFrame,
                             coordinateSpace: SketchCoordinateSpace) throws -> Curve {
        let a = localVector(start - frame.origin, in: frame)
        let b = localVector(end - frame.origin, in: frame)
        guard coordinateSpace.contains(a), coordinateSpace.contains(b) else {
            throw GeometryFailure(.reference, "The projected edge falls outside this sketch's coordinate range.", fields: .edges)
        }
        let projected = Curve.line(a, b)
        guard projected.isValid(in: coordinateSpace) else {
            throw GeometryFailure(.reference, "The edge projects to less than 0.001 mm on this plane. Choose another edge.",
                                  fields: .edges)
        }
        return projected
    }

    public static func add(_ curve: Curve, id: CADID, to draft: inout SketchDraft, construction: Bool = true) throws {
        guard curve.isValid(in: draft.coordinateSpace) else { throw invalidCurve }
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
        guard curve.isValid(in: draft.coordinateSpace) else { throw invalidCurve }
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
            }
            throw GeometryFailure(.reference, replacement, fields: .edges, sketchEntity: entity)
        }
        let anchors = fixedConstraintIndices(for: existing, in: draft)
        guard !anchors.isEmpty else {
            throw SketchError.invalid("The projected curve is missing its source-controlled constraints.")
        }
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
                draft.constraints[$0].kind == .lockCurve && draft.constraints[$0].refs == [ref]
                    && draft.constraints[$0].value == nil
            }
            return matches.count == 1 ? matches : []
        }
        let matches = [SketchRef(entity.id, .start), SketchRef(entity.id, .end)].compactMap { ref -> Int? in
            let indices = draft.constraints.indices.filter {
                draft.constraints[$0].kind == .fixPoint && draft.constraints[$0].refs == [ref]
            }
            guard let index = indices.first, indices.count == 1, case .point? = draft.constraints[index].value else { return nil }
            return index
        }
        return matches.count == 2 ? matches : []
    }

    private static func localVector(_ vector: SIMD3<Double>, in frame: SketchFrame) -> Point2 {
        Point2(simd_dot(vector, frame.xDirection), simd_dot(vector, frame.yDirection))
    }

    private static var invalidCurve: SketchError {
        .invalid("The projected sketch edge has invalid geometry.")
    }
}

public struct BodyVersion: Hashable, Sendable {
    public let bodyId: CADID
    public let featureId: CADID
    public init(_ bodyId: CADID, _ featureId: CADID) { self.bodyId = bodyId; self.featureId = featureId }
}

public enum FeatureInput: Equatable, Codable, Sendable {
    case datum(DatumPlane), profile(CADID), target(BodyVersion), tool(BodyVersion), face(BodyVersion, String), edge(BodyVersion, String)
    case vertex(BodyVersion, String)
    case pathNormal(CADID, CADID, SketchPathEndpoint)
    case projectedEdge(BodyVersion, String, CADID)

    public var producer: CADID? {
        switch self {
        case .datum: return nil
        case .profile(let id), .pathNormal(let id, _, _): return id
        case .target(let v), .tool(let v), .face(let v, _), .edge(let v, _), .vertex(let v, _), .projectedEdge(let v, _, _):
            return v.featureId
        }
    }

    fileprivate var isProjectedEdge: Bool {
        if case .projectedEdge = self { return true }
        return false
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        let role = try object.decode(String.self, forKey: "role"), kind = try object.decode(String.self, forKey: "kind")
        let base: Set<String> = ["role", "kind"]
        switch (role, kind) {
        case ("support", "datum"):
            try object.requireKeys(base.union(["plane"]))
            self = .datum(try object.decode(DatumPlane.self, forKey: "plane"))
        case ("support", "pathNormal"):
            try object.requireKeys(base.union(["featureId", "entityId", "endpoint"]))
            self = .pathNormal(try object.decode(CADID.self, forKey: "featureId"),
                               try object.decode(CADID.self, forKey: "entityId"),
                               try object.decode(SketchPathEndpoint.self, forKey: "endpoint"))
        case ("profile", "feature"):
            try object.requireKeys(base.union(["featureId"]))
            self = .profile(try object.decode(CADID.self, forKey: "featureId"))
        case ("target", "body"), ("tool", "body"):
            try object.requireKeys(base.union(["featureId", "bodyId"]))
            let body = BodyVersion(try object.decode(CADID.self, forKey: "bodyId"),
                                   try object.decode(CADID.self, forKey: "featureId"))
            self = role == "target" ? .target(body) : .tool(body)
        case ("support", "subshape"), ("edge", "subshape"), ("vertex", "subshape"), ("projection", "subshape"):
            var keys = base.union(["featureId", "bodyId", "subshapeType", "provenanceKey"])
            if role == "projection" { keys.insert("entityId") }
            try object.requireKeys(keys)
            let type = try object.decode(String.self, forKey: "subshapeType")
            let key = try object.decode(String.self, forKey: "provenanceKey")
            let expectedType = switch role {
            case "support": "face"
            case "vertex": "vertex"
            default: "edge"
            }
            guard type == expectedType, key.isProvenanceKey else {
                throw SketchError.invalid("Invalid subshape reference.")
            }
            let version = BodyVersion(try object.decode(CADID.self, forKey: "bodyId"),
                                      try object.decode(CADID.self, forKey: "featureId"))
            switch role {
            case "projection": self = .projectedEdge(version, key, try object.decode(CADID.self, forKey: "entityId"))
            case "support": self = .face(version, key)
            case "vertex": self = .vertex(version, key)
            default: self = .edge(version, key)
            }
        default: throw SketchError.invalid("Unsupported feature input.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        func version(_ value: BodyVersion) throws {
            try object.encode(value.bodyId, forKey: "bodyId")
            try object.encode(value.featureId, forKey: "featureId")
        }
        func subshape(_ role: String, _ type: String, _ target: BodyVersion, _ key: String) throws {
            try object.encode(role, forKey: "role")
            try object.encode("subshape", forKey: "kind")
            try object.encode(type, forKey: "subshapeType")
            try object.encode(key, forKey: "provenanceKey")
            try version(target)
        }
        switch self {
        case .datum(let plane):
            try object.encode("support", forKey: "role"); try object.encode("datum", forKey: "kind")
            try object.encode(plane, forKey: "plane")
        case .pathNormal(let path, let entity, let endpoint):
            try object.encode("support", forKey: "role")
            try object.encode("pathNormal", forKey: "kind")
            try object.encode(path, forKey: "featureId")
            try object.encode(entity, forKey: "entityId")
            try object.encode(endpoint, forKey: "endpoint")
        case .profile(let id):
            try object.encode("profile", forKey: "role"); try object.encode("feature", forKey: "kind")
            try object.encode(id, forKey: "featureId")
        case .target(let target), .tool(let target):
            let role = if case .tool = self { "tool" } else { "target" }
            try object.encode(role, forKey: "role"); try object.encode("body", forKey: "kind")
            try version(target)
        case .face(let target, let key):
            try subshape("support", "face", target, key)
        case .edge(let target, let key):
            try subshape("edge", "edge", target, key)
        case .vertex(let target, let key):
            try subshape("vertex", "vertex", target, key)
        case .projectedEdge(let target, let key, let entity):
            try subshape("projection", "edge", target, key)
            try object.encode(entity, forKey: "entityId")
        }
    }
}

public struct SketchParameters: Codable, Equatable, Sendable {
    public static let planeOffsetRange = -100_000.0...100_000.0
    public static let planeAngleRange = -Double.pi...Double.pi
    public static let pathAngleRange = (-2 * Double.pi)...(2 * Double.pi)
    public static let pathDistanceRange = 0.001...1_000_000.0

    /// The frame on the unshifted support, used to reattach to an edited face.
    public var frame: SketchFrame
    public var entities: [SketchEntity]
    public var constraints: [SketchConstraint]
    public var outlineOffsets: [SketchOutlineLink]
    public var rectangularPatterns: [SketchRectangularPattern]
    public var circularPatterns: [SketchCircularPattern]
    public var mirrorLinks: [SketchMirrorLink]
    public var planeOffset: Double
    public var planeAngle: Double?
    public var pathAngle: Double?
    public var pathDistance: Double?
    var hasLinkedCopies: Bool { !rectangularPatterns.isEmpty || !circularPatterns.isEmpty || !mirrorLinks.isEmpty }
    public var draft: SketchDraft {
        SketchDraft(entities: entities, constraints: constraints, outlineOffsets: outlineOffsets,
                    rectangularPatterns: rectangularPatterns, circularPatterns: circularPatterns, mirrorLinks: mirrorLinks)
    }

    public init(frame: SketchFrame, draft: SketchDraft, planeOffset: Double = 0,
                planeAngle: Double? = nil, pathAngle: Double? = nil, pathDistance: Double? = nil) {
        self.frame = frame
        // Linked copies are rebuilt from the solved source on every replay.
        let derived = draft.linkedCopyEntities
        entities = derived.isEmpty ? draft.entities : draft.entities.filter { !derived.contains($0.id) }
        constraints = draft.constraints
        outlineOffsets = draft.outlineOffsets
        rectangularPatterns = draft.rectangularPatterns
        circularPatterns = draft.circularPatterns
        mirrorLinks = draft.mirrorLinks
        self.planeOffset = planeOffset
        self.planeAngle = planeAngle
        self.pathAngle = pathAngle
        self.pathDistance = pathDistance
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["frame", "entities", "constraints", "outlineOffsets", "rectangularPatterns", "circularPatterns",
                                "mirrorLinks", "planeOffset", "planeAngle", "pathAngle", "pathDistance"])
        let entities = try object.decode([SketchEntity].self, forKey: "entities")
        let rectangular = try object.decodeIfPresent([SketchRectangularPattern].self, forKey: "rectangularPatterns") ?? []
        let circular = try object.decodeIfPresent([SketchCircularPattern].self, forKey: "circularPatterns") ?? []
        let mirrors = object.contains("mirrorLinks") ? try object.decode([SketchMirrorLink].self, forKey: "mirrorLinks") : []
        let derived = Set(rectangular.flatMap(\.outputIDs)).union(circular.flatMap(\.outputIDs)).union(mirrors.flatMap(\.outputIDs))
        guard derived.isDisjoint(with: entities.lazy.map(\.id)) else {
            throw SketchError.invalid("A stored sketch must omit linked pattern and mirror copies.")
        }
        self.init(frame: try object.decode(SketchFrame.self, forKey: "frame"),
                  draft: SketchDraft(entities: entities,
                                     constraints: try object.decode([SketchConstraint].self, forKey: "constraints"),
                                     outlineOffsets: try object.decodeIfPresent([SketchOutlineLink].self,
                                                                                forKey: "outlineOffsets") ?? [],
                                     rectangularPatterns: rectangular, circularPatterns: circular, mirrorLinks: mirrors),
                  planeOffset: try object.decodeIfPresent(Double.self, forKey: "planeOffset") ?? 0,
                  planeAngle: try object.decodeIfPresent(Double.self, forKey: "planeAngle"),
                  pathAngle: try object.decodeIfPresent(Double.self, forKey: "pathAngle"),
                  pathDistance: try object.decodeIfPresent(Double.self, forKey: "pathDistance"))
        try Self.validatePlaneOffset(planeOffset)
        if let planeAngle { try Self.validatePlaneAngle(planeAngle) }
        if let pathAngle { try Self.validatePathAngle(pathAngle) }
        if let pathDistance { try Self.validatePathDistance(pathDistance) }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(frame, forKey: "frame")
        try object.encode(entities, forKey: "entities")
        try object.encode(constraints, forKey: "constraints")
        if !outlineOffsets.isEmpty { try object.encode(outlineOffsets, forKey: "outlineOffsets") }
        if !rectangularPatterns.isEmpty { try object.encode(rectangularPatterns, forKey: "rectangularPatterns") }
        if !circularPatterns.isEmpty { try object.encode(circularPatterns, forKey: "circularPatterns") }
        if !mirrorLinks.isEmpty { try object.encode(mirrorLinks, forKey: "mirrorLinks") }
        if planeOffset != 0 { try object.encode(planeOffset, forKey: "planeOffset") }
        try object.encodeIfPresent(planeAngle, forKey: "planeAngle")
        try object.encodeIfPresent(pathAngle, forKey: "pathAngle")
        try object.encodeIfPresent(pathDistance, forKey: "pathDistance")
    }

    static func validatePlaneOffset(_ distance: Double) throws {
        guard planeOffsetRange.contains(distance) else {
            throw ModelInputError("Enter a sketch plane offset from −100,000 to 100,000 mm.", fields: .planeOffset)
        }
    }

    public static func validatePlaneAngle(_ angle: Double) throws {
        guard planeAngleRange.contains(angle) else {
            throw ModelInputError("Enter a sketch plane angle from −180° to 180°.", fields: .planeAngle)
        }
    }

    public static func validatePathAngle(_ angle: Double) throws {
        guard pathAngleRange.contains(angle) else {
            throw ModelInputError("Enter a path angle from −360° to 360°.", fields: .pathAngle)
        }
    }

    public static func validatePathDistance(_ distance: Double) throws {
        guard pathDistanceRange.contains(distance) else {
            throw ModelInputError("Enter a path distance from 0.001 to 1,000,000 mm.", fields: .pathDistance)
        }
    }
}

public struct RectangularCutPattern: Codable, Equatable, Sendable {
    public static let spacingMagnitude = 0.001...100_000.0
    public let columns: Int
    public let rows: Int
    public let columnSpacing: Double
    public let rowSpacing: Double

    public init(columns: Int, rows: Int, columnSpacing: Double, rowSpacing: Double) throws {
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
        self.columns = columns
        self.rows = rows
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["columns", "rows", "columnSpacing", "rowSpacing"])
        try self.init(columns: object.decode(Int.self, forKey: "columns"),
                      rows: object.decode(Int.self, forKey: "rows"),
                      columnSpacing: object.decode(Double.self, forKey: "columnSpacing"),
                      rowSpacing: object.decode(Double.self, forKey: "rowSpacing"))
    }
}

public struct CircularCutPattern: Equatable, Sendable {
    public let count: Int
    public let center: Point2
    public let sweep: Double

    public init(count: Int, center: Point2, sweep: Double) throws {
        guard (2...CutPattern.maximumInstances).contains(count) else {
            throw ModelInputError("A circular pattern needs 2 to \(CutPattern.maximumInstances) positions.", fields: .instances)
        }
        guard (1e-6...2 * Double.pi).contains(abs(sweep)) else {
            throw ModelInputError("Enter a nonzero sweep up to 360° in either direction.", fields: .sweep)
        }
        self.count = count
        self.center = center
        self.sweep = sweep
        try validateCenter(in: .planarFace)
    }

    public func validateCenter(in coordinates: SketchCoordinateSpace) throws {
        let limit = coordinates.coordinateLimit
        let label = Int(limit).formatted()
        guard abs(center.x) <= limit else {
            throw ModelInputError("Enter a pattern center X within ±\(label) mm.", fields: .patternCenterX)
        }
        guard abs(center.y) <= limit else {
            throw ModelInputError("Enter a pattern center Y within ±\(label) mm.", fields: .patternCenterY)
        }
    }

    private var isFullTurn: Bool { abs(sweep) == 2 * .pi }

    public var angularStep: Double {
        sweep / Double(isFullTurn ? count : count - 1)
    }

    public func angle(at position: Int) -> Double {
        if !isFullTurn && position == count - 1 { return sweep }
        return angularStep * Double(position)
    }
}

public enum HolePatternPosition: Codable, Hashable, Sendable {
    // Authored addresses are one-based and do not depend on the current grid width.
    case rectangular(row: Int, column: Int)
    case circular(instance: Int)

    public var title: String {
        switch self {
        case .rectangular(let row, let column): "Row \(row), Column \(column)"
        case .circular(let instance): "Instance \(instance)"
        }
    }

    public var isSeed: Bool {
        switch self {
        case .rectangular(row: 1, column: 1), .circular(instance: 1): true
        default: false
        }
    }

    fileprivate var archiveOrder: (Int, Int) {
        switch self {
        case .rectangular(let row, let column): (row, column)
        case .circular(let instance): (1, instance)
        }
    }

    fileprivate func canOmit(in pattern: CutPattern?) -> Bool {
        guard let pattern, !isSeed else { return false }
        let supported = 1...CutPattern.maximumInstances
        switch (self, pattern) {
        case (.rectangular(let row, let column), .rectangular):
            return supported.contains(row) && supported.contains(column) && row * column <= supported.upperBound
        case (.circular(let instance), .circular):
            return supported.contains(instance)
        default:
            return false
        }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        if object.contains("instance") {
            try object.requireKeys(["instance"])
            self = .circular(instance: try object.decode(Int.self, forKey: "instance"))
        } else {
            try object.requireKeys(["row", "column"])
            self = .rectangular(row: try object.decode(Int.self, forKey: "row"),
                                column: try object.decode(Int.self, forKey: "column"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        switch self {
        case .rectangular(let row, let column):
            try object.encode(row, forKey: "row")
            try object.encode(column, forKey: "column")
        case .circular(let instance):
            try object.encode(instance, forKey: "instance")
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
            (1...grid.rows).flatMap { row in
                (1...grid.columns).map { column in .rectangular(row: row, column: column) }
            }
        case .circular(let circle):
            (1...circle.count).map { .circular(instance: $0) }
        }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        if !object.contains("kind") {
            self = .rectangular(try RectangularCutPattern(from: decoder))
            return
        }
        guard try object.decode(String.self, forKey: "kind") == "circular" else {
            throw SketchError.invalid("Unsupported pattern type.")
        }
        try object.requireKeys(["kind", "count", "center", "sweep"])
        self = .circular(try CircularCutPattern(count: object.decode(Int.self, forKey: "count"),
                                                center: object.decode(Point2.self, forKey: "center"),
                                                sweep: object.decode(Double.self, forKey: "sweep")))
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .rectangular(let pattern):
            try pattern.encode(to: encoder)
        case .circular(let pattern):
            var object = encoder.container(keyedBy: WireKey.self)
            try object.encode("circular", forKey: "kind")
            try object.encode(pattern.count, forKey: "count")
            try object.encode(pattern.center, forKey: "center")
            try object.encode(pattern.sweep, forKey: "sweep")
        }
    }
}

public enum BodyCopyResult: String, CaseIterable, Codable, Sendable {
    case newBody, joinSource

    public var title: String {
        switch self {
        case .newBody: "New Body"
        case .joinSource: "Join Source"
        }
    }
}

public struct BodyPatternParameters: Codable, Equatable, Sendable {
    public typealias Result = BodyCopyResult

    public let plane: DatumPlane?
    public let faceFrame: SketchFrame?
    public let pattern: CutPattern
    public let result: Result

    public init(plane: DatumPlane, pattern: CutPattern, result: Result = .newBody) throws {
        if case .circular(let circular) = pattern { try circular.validateCenter(in: .datum) }
        self.plane = plane
        faceFrame = nil
        self.pattern = pattern
        self.result = result
    }

    public init(faceFrame: SketchFrame, pattern: CutPattern, result: Result = .newBody) throws {
        guard faceFrame.isValid else { throw SketchError.invalid("Invalid body pattern face frame.") }
        if case .circular(let circular) = pattern { try circular.validateCenter(in: .planarFace) }
        plane = nil
        self.faceFrame = faceFrame
        self.pattern = pattern
        self.result = result
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["plane", "faceFrame", "pattern", "result"])
        let pattern = try object.decode(CutPattern.self, forKey: "pattern")
        let result = try object.contains("result") ? object.decode(Result.self, forKey: "result") : .newBody
        switch (object.contains("plane"), object.contains("faceFrame")) {
        case (true, false):
            try self.init(plane: object.decode(DatumPlane.self, forKey: "plane"), pattern: pattern, result: result)
        case (false, true):
            try self.init(faceFrame: object.decode(SketchFrame.self, forKey: "faceFrame"), pattern: pattern, result: result)
        default:
            throw SketchError.invalid("A body pattern requires one datum plane or face frame.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encodeIfPresent(plane, forKey: "plane")
        try object.encodeIfPresent(faceFrame, forKey: "faceFrame")
        try object.encode(pattern, forKey: "pattern")
        if result != .newBody { try object.encode(result, forKey: "result") }
    }

    struct Placement {
        enum Motion {
            case rigid(RigidTransform)
            case rotate(origin: SIMD3<Double>, normal: SIMD3<Double>, angle: Double)
        }

        let provenanceKey: String
        let label: String
        let motion: Motion
    }

    func copies(of source: CADID, in frame: SketchFrame) -> [Placement] {
        let prefix = "pattern/\(source)"
        switch pattern {
        case .rectangular(let grid):
            var copies: [Placement] = []
            for row in 0..<grid.rows {
                for column in 0..<grid.columns where row != 0 || column != 0 {
                    let step = Point2(Double(column) * grid.columnSpacing, Double(row) * grid.rowSpacing)
                    let translation = step.x * frame.xDirection + step.y * frame.yDirection
                    copies.append(Placement(provenanceKey: "\(prefix)/rectangular/\(row)/\(column)",
                                            label: "Row \(row + 1), column \(column + 1)",
                                            motion: .rigid(RigidTransform(translation: translation))))
                }
            }
            return copies
        case .circular(let circle):
            return (1..<circle.count).map { position in
                let angle = circle.angle(at: position)
                let motion: Placement.Motion
                if plane != nil {
                    let movedCenter = Self.rotated(circle.center, by: angle)
                    let translation = frame.world(circle.center - movedCenter)
                    motion = .rigid(RigidTransform(rotation: frame.normal * angle, translation: translation))
                } else {
                    motion = .rotate(origin: frame.world(circle.center), normal: frame.normal, angle: angle)
                }
                return Placement(provenanceKey: "\(prefix)/circular/\(position)", label: "Position \(position + 1)",
                                 motion: motion)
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

    public static let offsetRange = -100_000.0...100_000.0
    public let offset: Double
    public let result: Result

    public init(offset: Double, result: Result = .newBody) throws {
        guard Self.offsetRange.contains(offset) else {
            throw ModelInputError("Enter a mirror plane offset from −100,000 to 100,000 mm.", fields: .amount)
        }
        self.offset = offset
        self.result = result
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["offset", "result"])
        let result = try object.contains("result") ? object.decode(Result.self, forKey: "result") : .newBody
        try self.init(offset: object.decode(Double.self, forKey: "offset"), result: result)
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(offset, forKey: "offset")
        if result != .newBody { try object.encode(result, forKey: "result") }
    }
}

public struct BodySplitParameters: Codable, Equatable, Sendable {
    public static let offsetRange = -100_000.0...100_000.0
    public let offset: Double

    public init(offset: Double) throws {
        guard Self.offsetRange.contains(offset) else {
            throw ModelInputError("Enter a split plane offset from −100,000 to 100,000 mm.", fields: .amount)
        }
        self.offset = offset
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["offset"])
        try self.init(offset: object.decode(Double.self, forKey: "offset"))
    }

    static func positiveOutputKey(for source: CADID) -> String {
        "split/\(source)/positive"
    }
}

public struct ShellParameters: Codable, Equatable, Sendable {
    public static let thicknessRange = 0.001...100_000.0
    /// Wall thickness in millimeters.
    public let thickness: Double
    /// Independent floor thickness in millimeters. A uniform shell inherits the wall thickness.
    public let floorThickness: Double?
    public var effectiveFloorThickness: Double { floorThickness ?? thickness }

    public init(thickness: Double, floorThickness: Double? = nil) throws {
        guard Self.thicknessRange.contains(thickness) else {
            throw ModelInputError("Enter a shell thickness from 0.001 to 100,000 mm.", fields: .amount)
        }
        if let floorThickness, !Self.thicknessRange.contains(floorThickness) {
            throw ModelInputError("Enter a floor thickness from 0.001 to 100,000 mm.", fields: .floorThickness)
        }
        self.thickness = thickness
        self.floorThickness = floorThickness
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["thickness", "floorThickness"])
        try self.init(thickness: object.decode(Double.self, forKey: "thickness"),
                      floorThickness: object.decodeIfPresent(Double.self, forKey: "floorThickness"))
    }
}

public struct DraftParameters: Codable, Equatable, Sendable {
    public static let angleMagnitude = 1e-6...(Double.pi / 6)
    /// Signed draft angle in radians. Positive angles taper in toward the end opposite the neutral face.
    public let angle: Double

    public init(angle: Double) throws {
        guard Self.angleMagnitude.contains(abs(angle)) else {
            throw ModelInputError("Enter a draft angle with a magnitude from 0.0000573° to 30°.", fields: .amount)
        }
        self.angle = angle
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["angle"])
        try self.init(angle: object.decode(Double.self, forKey: "angle"))
    }
}

public struct SweepParameters: Codable, Equatable, Sendable {
    public static let pathCountRange = 1...16
    public static let wallThicknessRange = 0.001...100_000.0

    public enum SectionProfile: Equatable, Sendable {
        case circle(center: Point2, radius: Double)
        case rectangle(center: Point2, width: Double, height: Double)
        case roundedRectangle(center: Point2, width: Double, height: Double, radius: Double)

        public var center: Point2 {
            switch self {
            case .circle(let center, _), .rectangle(let center, _, _), .roundedRectangle(let center, _, _, _): center
            }
        }
    }

    public let pathEntityIds: [CADID]
    public let wallThickness: Double?
    public let mode: ExtrudeParameters.Mode
    public let closesAtStation: Bool

    public init(pathEntityIds: [CADID], wallThickness: Double? = nil, mode: ExtrudeParameters.Mode = .newBody,
                closesAtStation: Bool = false) throws {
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
        if let wallThickness, !Self.wallThicknessRange.contains(wallThickness) {
            throw ModelInputError("Enter a wall thickness from 0.001 to 100,000 mm.", fields: .amount)
        }
        self.pathEntityIds = pathEntityIds
        self.wallThickness = wallThickness
        self.mode = mode
        self.closesAtStation = closesAtStation
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["pathEntityIds", "wallThickness", "mode", "closesAtStation"])
        let mode = try object.contains("mode") ? object.decode(ExtrudeParameters.Mode.self, forKey: "mode") : .newBody
        try self.init(pathEntityIds: object.decode([CADID].self, forKey: "pathEntityIds"),
                      wallThickness: object.decodeIfPresent(Double.self, forKey: "wallThickness"), mode: mode,
                      closesAtStation: object.decodeIfPresent(Bool.self, forKey: "closesAtStation") ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(pathEntityIds, forKey: "pathEntityIds")
        try object.encodeIfPresent(wallThickness, forKey: "wallThickness")
        if mode != .newBody { try object.encode(mode, forKey: "mode") }
        if closesAtStation { try object.encode(true, forKey: "closesAtStation") }
    }

    /// Identifies the section in sketch coordinates. Sweep validates its relationship to the path separately.
    public static func sectionProfile(in draft: SketchDraft) -> SectionProfile? {
        let profile = draft.entities.filter { !$0.construction }
        if profile.count == 1, case let .circle(center, radius) = profile[0].curve {
            return .circle(center: center, radius: radius)
        }
        guard profile.count == 4 || profile.count == 8 else { return nil }
        let edges = profile.compactMap { entity -> (start: Point2, end: Point2)? in
            guard case .line(let start, let end) = entity.curve, entity.curve.isValid(in: draft.coordinateSpace) else {
                return nil
            }
            return (start, end)
        }
        guard edges.count == 4, let longest = edges.max(by: {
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
            }), sides.insert(side).inserted else { return nil }
        }
        return .rectangle(center: midpoint, width: size.x, height: size.y)
    }

    public static func isPathSegment(_ entity: SketchEntity) -> Bool {
        !entity.construction
    }

    private struct PathSegment {
        let id: CADID
        let start: Point2
        let end: Point2

        init?(_ entity: SketchEntity) {
            guard SweepParameters.isPathSegment(entity), let start = entity.curve.point(.start),
                  let end = entity.curve.point(.end) else { return nil }
            id = entity.id
            self.start = start
            self.end = end
        }

        func exit(from point: Point2) -> Point2? {
            let atStart = SweepParameters.pathPointsMeet(point, start)
            let atEnd = SweepParameters.pathPointsMeet(point, end)
            guard atStart != atEnd else { return nil }
            return atStart ? end : start
        }
    }

    private static func pathPointsMeet(_ a: Point2, _ b: Point2) -> Bool {
        simd_distance(a, b) <= SketchSolver.linearTolerance
    }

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
        guard segments.count == selected.count,
              Set(segments.map(\.id)).count == selected.count else { return false }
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
        if let entity = draft.entities.first(where: { $0.id == first && isPathSegment($0) }), case .circle = entity.curve {
            guard point(start, liesOnCircle: entity.curve) else {
                throw ModelInputError("Center the section on the path circle.", fields: .path)
            }
            return [first]
        }
        let segments = draft.entities.compactMap(PathSegment.init)
        func neighbors(at point: Point2, excluding id: CADID) -> [(id: CADID, next: Point2)] {
            segments.flatMap { segment -> [(id: CADID, next: Point2)] in
                guard segment.id != id else { return [] }
                var matches: [(id: CADID, next: Point2)] = []
                if pathPointsMeet(point, segment.start) { matches.append((segment.id, segment.end)) }
                if pathPointsMeet(point, segment.end) { matches.append((segment.id, segment.start)) }
                return matches
            }
        }
        let branch = ModelInputError("The connected path branches. Use one segment or remove the branch in the path sketch.",
                                     fields: .path)
        let invalidStart = ModelInputError("Start at an open endpoint or follow a complete closed loop.", fields: .path)
        guard let segment = segments.first(where: { $0.id == first }) else {
            throw ModelInputError("Select a line, arc, spline, or circle to start the sweep path.", fields: .path)
        }
        guard let firstExit = segment.exit(from: start) else {
            throw ModelInputError("Center the section at one endpoint of the first path segment.", fields: .path)
        }
        var route = [first]
        let entry = pathPointsMeet(start, segment.start) ? segment.start : segment.end
        let predecessors = neighbors(at: entry, excluding: first)
        guard predecessors.count <= 1 else { throw branch }
        let predecessor = predecessors.first?.id
        var current = first
        var exit = firstExit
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
            guard route.count < pathCountRange.upperBound else {
                throw ModelInputError("A sweep path can contain up to 16 segments.", fields: .path)
            }
            route.append(match.id)
            current = match.id
            exit = match.next
        }
    }
}

public struct HoleParameters: Codable, Equatable, Sendable {
    private static let entranceDepthRange = 0.001...100_000.0
    public static let drillPointAngleRange = 1e-6...(Double.pi - 1e-6)
    public static let sketchCenterCount = 1...100

    public enum PlacementOrigin: String, CaseIterable, Codable, Sendable {
        case authoredFrame, faceCentroid
    }

    public enum Depth: Equatable, Sendable {
        case blind(Double)
        case throughAll
        case toFace
    }

    public enum Entrance: Equatable, Sendable {
        case standard
        case counterbore(diameter: Double, depth: Double)
        case countersink(diameter: Double, angle: Double)

    }

    public struct PitchCircle: Codable, Equatable, Sendable {
        public static let diameterRange = 0.002...100_000.0
        public static let seedAngleRange = (-2 * Double.pi)...(2 * Double.pi)

        public let diameter: Double
        /// Angle in radians from local +X toward +Y.
        public let seedAngle: Double

        public init(diameter: Double, seedAngle: Double) throws {
            guard Self.diameterRange.contains(diameter) else {
                throw ModelInputError("Enter a pitch diameter from 0.002 to 100,000 mm.", fields: .pitchDiameter)
            }
            guard Self.seedAngleRange.contains(seedAngle) else {
                throw ModelInputError("Enter a seed angle from −360° to 360°.", fields: .seedAngle)
            }
            self.diameter = diameter
            self.seedAngle = seedAngle
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: WireKey.self)
            try object.requireKeys(["diameter", "seedAngle"])
            try self.init(diameter: object.decode(Double.self, forKey: "diameter"),
                          seedAngle: object.decode(Double.self, forKey: "seedAngle"))
        }

        public func center(around orbitCenter: Point2) -> Point2 {
            orbitCenter + (diameter / 2) * Point2(cos(seedAngle), sin(seedAngle))
        }
    }

    public let frame: SketchFrame
    public let center: Point2
    public let diameter: Double
    public let depth: Depth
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
    // Original Hole records used the support plane without its boundary.
    public private(set) var requiresCenterOnFace = true

    public init(frame: SketchFrame, pitchCircle: PitchCircle, diameter: Double, depth: Depth,
                entrance: Entrance = .standard, circularPattern: CircularCutPattern,
                placementOrigin: PlacementOrigin = .authoredFrame,
                omittedPositions: Set<HolePatternPosition> = [], drillPointAngle: Double? = nil) throws {
        try self.init(frame: frame, center: circularPattern.center, diameter: diameter, depth: depth,
                      entrance: entrance, pattern: .circular(circularPattern), pitchCircle: pitchCircle,
                      placementOrigin: placementOrigin, omittedPositions: omittedPositions,
                      drillPointAngle: drillPointAngle)
    }

    /// With a pitch circle, the seed center is derived from the circular pattern's orbit center.
    public init(frame: SketchFrame, center: Point2, diameter: Double, depth: Depth,
                entrance: Entrance = .standard, pattern: CutPattern? = nil, pitchCircle: PitchCircle? = nil,
                placementOrigin: PlacementOrigin = .authoredFrame,
                omittedPositions: Set<HolePatternPosition> = [], drillPointAngle: Double? = nil,
                sketchCenters: [CADID]? = nil) throws {
        if let sketchCenters {
            guard Self.sketchCenterCount.contains(sketchCenters.count), Set(sketchCenters).count == sketchCenters.count else {
                throw ModelInputError("Choose 1 to 100 distinct circle or arc centers.", fields: .profile)
            }
            guard center == .zero, placementOrigin == .authoredFrame, pattern == nil, pitchCircle == nil,
                  omittedPositions.isEmpty else {
                throw ModelInputError("Sketch centers define all hole positions.", fields: .profile)
            }
        }
        let limit = SketchCoordinateSpace.planarFace.coordinateLimit
        let seedCenter: Point2
        if let pitchCircle {
            guard case .circular(let orbit) = pattern else {
                throw ModelInputError("Pitch diameter and seed angle require a circular hole pattern.", fields: .pitchDiameter, .seedAngle)
            }
            seedCenter = pitchCircle.center(around: orbit.center)
            guard abs(seedCenter.x) <= limit, abs(seedCenter.y) <= limit else {
                throw ModelInputError("Adjust the pitch circle so the seed center stays within ±\(Int(limit).formatted()) mm.",
                                      fields: .pitchDiameter, .seedAngle)
            }
        } else {
            guard abs(center.x) <= limit else {
                throw ModelInputError("Enter a hole center X within ±\(Int(limit).formatted()) mm.", fields: .centerX)
            }
            guard abs(center.y) <= limit else {
                throw ModelInputError("Enter a hole center Y within ±\(Int(limit).formatted()) mm.", fields: .centerY)
            }
            seedCenter = center
        }
        guard (0.002...100_000).contains(diameter) else {
            throw ModelInputError("Enter a shaft diameter from 0.002 to 100,000 mm.", fields: .diameter)
        }
        guard omittedPositions.allSatisfy({ $0.canOmit(in: pattern) }) else {
            throw SketchError.invalid("Omitted positions must identify copies in the hole's pattern type.")
        }
        self.frame = frame
        self.center = seedCenter
        self.diameter = diameter
        self.depth = depth
        self.entrance = entrance
        self.pattern = pattern
        self.pitchCircle = pitchCircle
        self.placementOrigin = placementOrigin
        self.omittedPositions = omittedPositions
        self.drillPointAngle = drillPointAngle
        self.sketchCenters = sketchCenters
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
            guard (0.001...100_000).contains(blindDepth) else {
                throw ModelInputError("Enter a blind depth from 0.001 to 100,000 mm.", fields: .blindDepth)
            }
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
            guard Self.drillPointAngleRange.contains(drillPointAngle) else {
                throw ModelInputError("Enter a drill point included angle greater than 0° and less than 180°.",
                                      fields: .drillPointAngle)
            }
            let pointDepth = Self.drillPointDepth(diameter: diameter, angle: drillPointAngle)
            guard pointDepth >= 0.001 else {
                throw ModelInputError("Adjust the drill point angle so the point is at least 0.001 mm deep.",
                                      fields: .drillPointAngle)
            }
            guard blindDepth + pointDepth <= 100_000 else {
                throw ModelInputError("Adjust the cylindrical depth or drill point angle so the total depth is at most 100,000 mm.",
                                      fields: .blindDepth, .drillPointAngle)
            }
        }
    }

    /// Axial depth of the drill point for a shaft diameter and included angle in radians.
    public static func drillPointDepth(diameter: Double, angle: Double) -> Double {
        diameter / 2 / tan(angle / 2)
    }

    public var drillPointDepth: Double? {
        drillPointAngle.map { Self.drillPointDepth(diameter: diameter, angle: $0) }
    }

    public var totalBlindDepth: Double? {
        guard case .blind(let depth) = depth else { return nil }
        return depth + (drillPointDepth ?? 0)
    }

    public static func acceptsEntranceDiameter(_ entrance: Double, forShaft shaft: Double) -> Bool {
        guard entrance.isFinite, shaft.isFinite, entrance <= 100_000 else { return false }
        return (entrance - shaft) + (entrance.ulp + shaft.ulp) / 2 >= 0.002
    }

    public static func sketchCenter(in curve: Curve) -> Point2? {
        switch curve {
        case .circle(let center, _), .arc(let center, _, _, _): center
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

    var seat: (diameter: Double, depth: Double, roundoff: Double)? {
        switch entrance {
        case .standard:
            return nil
        case .counterbore(let diameter, let depth):
            return (diameter, depth, 0)
        case .countersink(let outerDiameter, let angle):
            let divisor = 2 * tan(angle / 2)
            let depth = (outerDiameter - diameter) / divisor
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
        guard sketchCenters == nil, placementOrigin == .authoredFrame, pitchCircle == nil,
              let previous, !previous.requiresCenterOnFace,
              frame == previous.frame, center == previous.center else { return self }
        var result = self
        result.requiresCenterOnFace = false
        return result
    }

    private enum DepthKind: String, Codable { case blind, throughAll, toFace }
    private enum EntranceKind: String, Codable { case standard, counterbore, countersink }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        let depthKind = try object.decode(DepthKind.self, forKey: "depthKind")
        let entranceKind = try object.decode(EntranceKind.self, forKey: "entrance")
        var keys: Set<String> = ["frame", "center", "diameter", "depthKind", "entrance", "pattern",
                                 "centerOnFace", "pitchCircle", "placementOrigin", "omittedPositions", "sketchCenters"]
        let depth: Depth
        switch depthKind {
        case .blind:
            keys.formUnion(["depth", "drillPointAngle"])
            depth = .blind(try object.decode(Double.self, forKey: "depth"))
        case .throughAll:
            depth = .throughAll
        case .toFace:
            depth = .toFace
        }
        let entrance: Entrance
        switch entranceKind {
        case .standard:
            entrance = .standard
        case .counterbore:
            keys.formUnion(["entranceDiameter", "entranceDepth"])
            entrance = .counterbore(diameter: try object.decode(Double.self, forKey: "entranceDiameter"),
                                    depth: try object.decode(Double.self, forKey: "entranceDepth"))
        case .countersink:
            keys.formUnion(["entranceDiameter", "entranceAngle"])
            entrance = .countersink(diameter: try object.decode(Double.self, forKey: "entranceDiameter"),
                                    angle: try object.decode(Double.self, forKey: "entranceAngle"))
        }
        try object.requireKeys(keys)
        let placementOrigin = if object.contains("placementOrigin") {
            try object.decode(PlacementOrigin.self, forKey: "placementOrigin")
        } else {
            PlacementOrigin.authoredFrame
        }
        let omissions = object.contains("omittedPositions")
            ? try object.decode([HolePatternPosition].self, forKey: "omittedPositions") : []
        let omittedPositions = Set(omissions)
        guard omittedPositions.count == omissions.count else {
            throw SketchError.invalid("A hole pattern position can be omitted only once.")
        }
        try self.init(frame: object.decode(SketchFrame.self, forKey: "frame"),
                      center: object.decode(Point2.self, forKey: "center"),
                      diameter: object.decode(Double.self, forKey: "diameter"), depth: depth, entrance: entrance,
                      pattern: object.decodeIfPresent(CutPattern.self, forKey: "pattern"),
                      pitchCircle: object.decodeIfPresent(PitchCircle.self, forKey: "pitchCircle"),
                      placementOrigin: placementOrigin, omittedPositions: omittedPositions,
                      drillPointAngle: object.contains("drillPointAngle")
                          ? object.decode(Double.self, forKey: "drillPointAngle") : nil,
                      sketchCenters: object.contains("sketchCenters")
                          ? object.decode([CADID].self, forKey: "sketchCenters") : nil)
        let centerOnFace = try object.decodeIfPresent(Bool.self, forKey: "centerOnFace") ?? false
        requiresCenterOnFace = sketchCenters != nil || placementOrigin == .faceCentroid || pitchCircle != nil || centerOnFace
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(frame, forKey: "frame")
        try object.encode(center, forKey: "center")
        if placementOrigin != .authoredFrame { try object.encode(placementOrigin, forKey: "placementOrigin") }
        if requiresCenterOnFace { try object.encode(true, forKey: "centerOnFace") }
        try object.encode(diameter, forKey: "diameter")
        switch depth {
        case .blind(let value):
            try object.encode(DepthKind.blind, forKey: "depthKind")
            try object.encode(value, forKey: "depth")
            try object.encodeIfPresent(drillPointAngle, forKey: "drillPointAngle")
        case .throughAll:
            try object.encode(DepthKind.throughAll, forKey: "depthKind")
        case .toFace:
            try object.encode(DepthKind.toFace, forKey: "depthKind")
        }
        switch entrance {
        case .standard:
            try object.encode(EntranceKind.standard, forKey: "entrance")
        case .counterbore(let diameter, let depth):
            try object.encode(EntranceKind.counterbore, forKey: "entrance")
            try object.encode(diameter, forKey: "entranceDiameter")
            try object.encode(depth, forKey: "entranceDepth")
        case .countersink(let diameter, let angle):
            try object.encode(EntranceKind.countersink, forKey: "entrance")
            try object.encode(diameter, forKey: "entranceDiameter")
            try object.encode(angle, forKey: "entranceAngle")
        }
        try object.encodeIfPresent(pattern, forKey: "pattern")
        try object.encodeIfPresent(pitchCircle, forKey: "pitchCircle")
        try object.encodeIfPresent(sketchCenters, forKey: "sketchCenters")
        if !omittedPositions.isEmpty {
            try object.encode(omittedPositions.sorted { $0.archiveOrder < $1.archiveOrder }, forKey: "omittedPositions")
        }
    }
}

public struct ExtrudeParameters: Codable, Equatable, Sendable {
    public static let startOffsetRange = -100_000.0...100_000.0

    public enum Direction: String, CaseIterable, Codable, Sendable { case normal, reverse, symmetric }
    public enum Mode: String, CaseIterable, Codable, Sendable {
        case newBody, join, cut
        public var title: String { self == .newBody ? "New Body" : rawValue.capitalized }
    }
    public enum Extent: String, CaseIterable, Codable, Sendable {
        case distance, throughAll, toFace
        public var title: String {
            switch self {
            case .distance: "Fixed Depth"
            case .throughAll: "Through All"
            case .toFace: "To Face"
            }
        }
    }

    public var distance: Double
    public var direction: Direction
    public var mode: Mode
    public var extent: Extent
    public var pattern: CutPattern?
    public var thinWallThickness: Double?
    public var startOffset: Double?
    public var profileCurveIDs: [CADID]?

    public init(distance: Double, direction: Direction = .normal, mode: Mode = .newBody,
                extent: Extent = .distance, pattern: CutPattern? = nil, thinWallThickness: Double? = nil,
                startOffset: Double? = nil, profileCurveIDs: [CADID]? = nil) {
        self.distance = distance
        self.direction = direction
        self.mode = mode
        self.extent = extent
        self.pattern = pattern
        self.thinWallThickness = thinWallThickness
        self.startOffset = startOffset
        self.profileCurveIDs = profileCurveIDs
    }

    func validate() throws {
        guard (0.001...100_000).contains(distance) else { throw SketchError.invalid("Invalid extrusion distance.") }
        guard mode == .cut || extent != .throughAll else {
            throw SketchError.invalid("Through All requires a cut.")
        }
        guard mode != .newBody || pattern == nil else {
            throw SketchError.invalid("Extrusion patterns require Join or Cut.")
        }
        guard extent != .toFace || direction != .symmetric else {
            throw SketchError.invalid("To Face requires the Normal or Reverse direction.")
        }
        if let thinWallThickness { try Self.validateThinWallThickness(thinWallThickness) }
        if let startOffset { try Self.validateStartOffset(startOffset) }
        if let profileCurveIDs {
            guard thinWallThickness == nil else {
                throw ModelInputError("Use Solid Profile to select individual contours.", fields: .profile)
            }
            guard !profileCurveIDs.isEmpty, Set(profileCurveIDs).count == profileCurveIDs.count else {
                throw ModelInputError("Select at least one contour and include each curve once.", fields: .profile)
            }
        }
    }

    static func validateThinWallThickness(_ thickness: Double) throws {
        guard SketchDraft.thinWallThicknessRange.contains(thickness) else {
            throw ModelInputError("Enter a wall thickness from 0.002 to 100,000 mm.", fields: .thinWallThickness)
        }
    }

    public static func validateStartOffset(_ offset: Double) throws {
        guard startOffsetRange.contains(offset) else {
            throw ModelInputError("Enter a start offset from −100,000 to 100,000 mm.", fields: .startOffset)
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

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["distance", "direction", "mode", "extent", "pattern", "thinWallThickness", "startOffset", "profileCurveIDs"])
        let thinWallThickness = object.contains("thinWallThickness")
            ? try object.decode(Double.self, forKey: "thinWallThickness") : nil
        let startOffset = object.contains("startOffset")
            ? try object.decode(Double.self, forKey: "startOffset") : nil
        let profileCurveIDs = object.contains("profileCurveIDs")
            ? try object.decode([CADID].self, forKey: "profileCurveIDs") : nil
        self.init(distance: try object.decode(Double.self, forKey: "distance"),
                  direction: try object.decode(Direction.self, forKey: "direction"),
                  mode: try object.decode(Mode.self, forKey: "mode"),
                  extent: try object.decodeIfPresent(Extent.self, forKey: "extent") ?? .distance,
                  pattern: try object.decodeIfPresent(CutPattern.self, forKey: "pattern"),
                  thinWallThickness: thinWallThickness, startOffset: startOffset, profileCurveIDs: profileCurveIDs)
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(distance, forKey: "distance")
        try object.encode(direction, forKey: "direction")
        try object.encode(mode, forKey: "mode")
        if extent != .distance { try object.encode(extent, forKey: "extent") }
        try object.encodeIfPresent(pattern, forKey: "pattern")
        try object.encodeIfPresent(thinWallThickness, forKey: "thinWallThickness")
        try object.encodeIfPresent(startOffset, forKey: "startOffset")
        try object.encodeIfPresent(profileCurveIDs, forKey: "profileCurveIDs")
    }

    func sweepRange(frame: SketchFrame, target: SolidProperties?) -> (start: Double, distance: Double) {
        guard extent == .throughAll, let target else {
            let start = direction == .symmetric ? -distance / 2 : 0
            return (start, direction == .reverse ? -distance : distance)
        }

        // Project the target's world bounds onto the start plane normal. Using bounds
        // can extend the temporary tool past the stock, but never short of it.
        let normal = frame.normal
        let center = (target.minimum + target.maximum) / 2
        let halfSize = (target.maximum - target.minimum) / 2
        let projectedCenter = simd_dot(center - frame.origin, normal)
        let projectedHalfSize = simd_dot(halfSize, simd_abs(normal))
        let clearance = 0.01
        let low = min(-clearance, projectedCenter - projectedHalfSize - clearance)
        let high = max(clearance, projectedCenter + projectedHalfSize + clearance)
        switch direction {
        case .normal: return (0, high)
        case .reverse: return (0, low)
        case .symmetric: return (low, high - low)
        }
    }
}

public struct RevolveParameters: Codable, Equatable, Sendable {
    public enum Axis: Hashable, Sendable {
        case constructionLine(CADID), sketchX, sketchY, referenceEdge
    }

    public var angle: Double
    public var mode: ExtrudeParameters.Mode
    public var axis: Axis
    public var profileCurveIDs: [CADID]?
    public var pattern: CutPattern?

    public var axisEntityId: CADID? {
        if case .constructionLine(let id) = axis { return id }
        return nil
    }

    public init(angle: Double, mode: ExtrudeParameters.Mode = .newBody, axisEntityId: CADID,
                profileCurveIDs: [CADID]? = nil, pattern: CutPattern? = nil) {
        self.init(angle: angle, mode: mode, axis: .constructionLine(axisEntityId),
                  profileCurveIDs: profileCurveIDs, pattern: pattern)
    }

    public init(angle: Double, mode: ExtrudeParameters.Mode = .newBody, axis: Axis,
                profileCurveIDs: [CADID]? = nil, pattern: CutPattern? = nil) {
        self.angle = angle
        self.mode = mode
        self.axis = axis
        self.profileCurveIDs = profileCurveIDs
        self.pattern = pattern
    }

    /// Converts the directed world-space endpoints of a straight edge to the profile plane.
    public static func referenceAxis(start: SIMD3<Double>, end: SIMD3<Double>, in frame: SketchFrame) throws
        -> (start: Point2, end: Point2) {
        let first = start - frame.origin, last = end - frame.origin
        let direction = end - start
        let normal = frame.normal
        guard abs(simd_dot(first, normal)) <= SketchSolver.linearTolerance,
              abs(simd_dot(last, normal)) <= SketchSolver.linearTolerance,
              abs(simd_dot(direction, normal)) <= simd_length(direction) * sin(SketchSolver.angularTolerance) else {
            throw GeometryFailure(.reference, "Choose a straight edge lying in the profile sketch plane.", fields: .axis)
        }
        func local(_ offset: SIMD3<Double>) -> Point2 {
            Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
        }
        let a = local(first), b = local(last)
        let length = simd_distance(a, b)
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
        guard (1e-6...2 * Double.pi).contains(abs(angle)) else { throw SketchError.invalid("Invalid revolve angle.") }
        try validatePattern()
        if let profileCurveIDs {
            guard !profileCurveIDs.isEmpty, Set(profileCurveIDs).count == profileCurveIDs.count else {
                throw ModelInputError("Select at least one contour and include each curve once.", fields: .profile)
            }
            if let axisEntityId, profileCurveIDs.contains(axisEntityId) {
                throw ModelInputError("Choose the construction axis separately from the profile contours.", fields: .profile)
            }
        }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["angle", "mode", "axisEntityId", "axis", "profileCurveIDs", "pattern"])
        let axis: Axis
        if object.contains("axis") {
            guard !object.contains("axisEntityId") else {
                throw SketchError.invalid("A Revolve must have exactly one axis source.")
            }
            switch try object.decode(String.self, forKey: "axis") {
            case "sketchX": axis = .sketchX
            case "sketchY": axis = .sketchY
            case "referenceEdge": axis = .referenceEdge
            default: throw SketchError.invalid("Unknown Revolve axis source.")
            }
        } else {
            axis = .constructionLine(try object.decode(CADID.self, forKey: "axisEntityId"))
        }
        let profileCurveIDs = object.contains("profileCurveIDs")
            ? try object.decode([CADID].self, forKey: "profileCurveIDs") : nil
        let pattern = object.contains("pattern") ? try object.decode(CutPattern.self, forKey: "pattern") : nil
        self.init(angle: try object.decode(Double.self, forKey: "angle"),
                  mode: try object.decode(ExtrudeParameters.Mode.self, forKey: "mode"),
                  axis: axis, profileCurveIDs: profileCurveIDs, pattern: pattern)
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(angle, forKey: "angle")
        try object.encode(mode, forKey: "mode")
        switch axis {
        case .constructionLine(let id): try object.encode(id, forKey: "axisEntityId")
        case .sketchX: try object.encode("sketchX", forKey: "axis")
        case .sketchY: try object.encode("sketchY", forKey: "axis")
        case .referenceEdge: try object.encode("referenceEdge", forKey: "axis")
        }
        try object.encodeIfPresent(profileCurveIDs, forKey: "profileCurveIDs")
        try object.encodeIfPresent(pattern, forKey: "pattern")
    }
}

public enum BooleanOperation: String, CaseIterable, Codable, Sendable {
    case union, cut, intersect

    public var title: String {
        switch self {
        case .union: "Union"
        case .cut: "Cut"
        case .intersect: "Intersect"
        }
    }
}

public struct VariableFilletParameters: Equatable, Sendable {
    public static let radiusRange = 0.001...100_000.0

    public let startRadius: Double
    public let endRadius: Double
    public let startVertexKey: String
    public let endVertexKey: String

    public init(startRadius: Double, endRadius: Double, startVertexKey: String, endVertexKey: String) throws {
        guard Self.radiusRange.contains(startRadius) else {
            throw ModelInputError("Enter a start radius from 0.001 to 100,000 mm.", fields: .amount)
        }
        guard Self.radiusRange.contains(endRadius) else {
            throw ModelInputError("Enter an end radius from 0.001 to 100,000 mm.", fields: .filletEndRadius)
        }
        guard startVertexKey.isProvenanceKey, endVertexKey.isProvenanceKey, startVertexKey != endVertexKey else {
            throw ModelInputError("Choose two distinct endpoints of the fillet path.", fields: .support)
        }
        self.startRadius = startRadius
        self.endRadius = endRadius
        self.startVertexKey = startVertexKey
        self.endVertexKey = endVertexKey
    }
}

public struct TwoDistanceChamferParameters: Equatable, Sendable {
    public static let distanceRange = 0.001...100_000.0

    /// Setback measured on the reference face.
    public let distance: Double
    /// Setback measured on the other face of each edge.
    public let otherDistance: Double

    public init(distance: Double, otherDistance: Double) throws {
        guard Self.distanceRange.contains(distance) else {
            throw ModelInputError("Enter a reference-face distance from 0.001 to 100,000 mm.", fields: .amount)
        }
        guard Self.distanceRange.contains(otherDistance) else {
            throw ModelInputError("Enter an other-face distance from 0.001 to 100,000 mm.", fields: .otherChamferDistance)
        }
        self.distance = distance
        self.otherDistance = otherDistance
    }
}

public struct DistanceAngleChamferParameters: Equatable, Sendable {
    public static let distanceRange = TwoDistanceChamferParameters.distanceRange
    public static let angleRange = 1e-6...(Double.pi - 1e-6)

    /// Setback measured on the reference face.
    public let distance: Double
    /// Angle between the bevel and the reference face, in radians.
    public let angle: Double

    public init(distance: Double, angle: Double) throws {
        guard Self.distanceRange.contains(distance) else {
            throw ModelInputError("Enter a reference-face distance from 0.001 to 100,000 mm.", fields: .amount)
        }
        guard Self.angleRange.contains(angle) else {
            throw ModelInputError("Enter a chamfer angle greater than 0° and less than 180°.", fields: .chamferAngle)
        }
        self.distance = distance
        self.angle = angle
    }
}

public struct RigidTransform: Codable, Equatable, Sendable {
    public struct FaceAlignment: Codable, Equatable, Sendable {
        public enum NormalRelation: String, CaseIterable, Codable, Sendable { case opposed, same }
        public enum ReferenceKind: String, Codable, Sendable { case planarFace, circularEdge }

        public static let gapRange = -100_000.0...100_000.0
        public static let twistRange = (-2 * Double.pi)...(2 * Double.pi)

        public let gap: Double
        public let twist: Double
        public let normalRelation: NormalRelation
        public let referenceKind: ReferenceKind

        public init(gap: Double = 0, twist: Double = 0, normalRelation: NormalRelation = .opposed,
                    referenceKind: ReferenceKind = .planarFace) throws {
            guard Self.gapRange.contains(gap) else {
                let dimension = referenceKind == .planarFace ? "a face gap" : "an axial offset"
                throw ModelInputError("Enter \(dimension) from −100,000 to 100,000 mm.", fields: .alignmentGap)
            }
            guard Self.twistRange.contains(twist) else {
                throw ModelInputError("Enter a twist from −360° to 360°.", fields: .alignmentTwist)
            }
            self.gap = gap
            self.twist = twist
            self.normalRelation = normalRelation
            self.referenceKind = referenceKind
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: WireKey.self)
            try object.requireKeys(["gap", "twist", "normalRelation", "referenceKind"])
            let kind = object.contains("referenceKind")
                ? try object.decode(ReferenceKind.self, forKey: "referenceKind") : .planarFace
            try self.init(gap: object.decode(Double.self, forKey: "gap"),
                          twist: object.decode(Double.self, forKey: "twist"),
                          normalRelation: object.decode(NormalRelation.self, forKey: "normalRelation"),
                          referenceKind: kind)
        }

        public func encode(to encoder: Encoder) throws {
            var object = encoder.container(keyedBy: WireKey.self)
            try object.encode(gap, forKey: "gap")
            try object.encode(twist, forKey: "twist")
            try object.encode(normalRelation, forKey: "normalRelation")
            if referenceKind != .planarFace { try object.encode(referenceKind, forKey: "referenceKind") }
        }
    }

    public var rotation: SIMD3<Double>
    public var translation: SIMD3<Double>
    public let faceAlignment: FaceAlignment?

    public init(rotation: SIMD3<Double> = .zero, translation: SIMD3<Double> = .zero) {
        self.rotation = rotation
        self.translation = translation
        faceAlignment = nil
    }

    public init(faceAlignment: FaceAlignment) {
        rotation = .zero
        translation = .zero
        self.faceAlignment = faceAlignment
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["rotation", "translation", "faceAlignment"])
        rotation = try object.decode(SIMD3<Double>.self, forKey: "rotation")
        translation = try object.decode(SIMD3<Double>.self, forKey: "translation")
        faceAlignment = try object.decodeIfPresent(FaceAlignment.self, forKey: "faceAlignment")
        guard faceAlignment == nil || (rotation == .zero && translation == .zero) else {
            throw SketchError.invalid("An aligned move cannot mix reference placement with world-axis values.")
        }
    }
}

public struct ImportedPart: Codable, Equatable, Sendable {
    public let bodyId: CADID
    public let partKey: String
    public let instancePath: [String]
    public let instanceNames: [String]
    public let bodySlot: Int
    public let sourceUnit: String
    public let millimetersPerSourceUnit: Double
    public let rgba: [Double]?
    public let payloadPath: String

    public init(bodyId: CADID, partKey: String, payload: CADID, instancePath: [String] = [], instanceNames: [String] = [],
                bodySlot: Int = 0, sourceUnit: String = "mm", millimetersPerSourceUnit: Double = 1, rgba: [Double]? = nil) {
        self.bodyId = bodyId
        self.partKey = partKey
        self.instancePath = instancePath
        self.instanceNames = instanceNames.contains { !$0.isEmpty } ? instanceNames : []
        self.bodySlot = bodySlot
        self.sourceUnit = sourceUnit
        self.millimetersPerSourceUnit = millimetersPerSourceUnit
        self.rgba = rgba
        payloadPath = "geometry/\(payload).brep"
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["bodyId", "partKey", "instancePath", "instanceNames", "bodySlot", "sourceUnit",
                                "millimetersPerSourceUnit", "rgba", "payloadPath"])
        bodyId = try object.decode(CADID.self, forKey: "bodyId")
        partKey = try object.decode(String.self, forKey: "partKey")
        let path = try object.decode([String].self, forKey: "instancePath")
        instancePath = path
        let names = try object.decodeIfPresent([String].self, forKey: "instanceNames")
        guard names.map({ $0.count == path.count && $0.allSatisfy { $0.unicodeScalars.count <= 128 } }) ?? true else {
            throw SketchError.invalid("Invalid STEP occurrence names.")
        }
        instanceNames = names.flatMap { values in values.contains { !$0.isEmpty } ? values : nil } ?? []
        bodySlot = try object.decode(Int.self, forKey: "bodySlot")
        sourceUnit = try object.decode(String.self, forKey: "sourceUnit")
        millimetersPerSourceUnit = try object.decode(Double.self, forKey: "millimetersPerSourceUnit")
        rgba = try object.decodeIfPresent([Double].self, forKey: "rgba")
        payloadPath = try object.decode(String.self, forKey: "payloadPath")
        guard bodySlot >= 0, millimetersPerSourceUnit.isFinite, millimetersPerSourceUnit > 0,
              rgba.map({ $0.count == 4 && $0.allSatisfy { (0...1).contains($0) } }) ?? true else {
            throw SketchError.invalid("Invalid STEP body metadata.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(bodyId, forKey: "bodyId")
        try object.encode(partKey, forKey: "partKey")
        try object.encode(instancePath, forKey: "instancePath")
        if !instanceNames.isEmpty { try object.encode(instanceNames, forKey: "instanceNames") }
        try object.encode(bodySlot, forKey: "bodySlot")
        try object.encode(sourceUnit, forKey: "sourceUnit")
        try object.encode(millimetersPerSourceUnit, forKey: "millimetersPerSourceUnit")
        try object.encode(rgba, forKey: "rgba")
        try object.encode(payloadPath, forKey: "payloadPath")
    }
}

struct SweepCapKeys: Codable, Equatable, Sendable {
    let start: String
    let end: String

    init(start: String, end: String) {
        self.start = start
        self.end = end
    }

    init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["start", "end"])
        self.init(start: try object.decode(String.self, forKey: "start"),
                  end: try object.decode(String.self, forKey: "end"))
        guard start != end, [start, end].allSatisfy({ key in
            key.hasPrefix("shape/") && key.utf8.count == 70
                && key.utf8.dropFirst(6).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }) else { throw SketchError.invalid("Invalid sweep cap provenance keys.") }
    }
}

public struct FeatureOutput: Codable, Equatable, Sendable {
    public enum Disposition: String, Codable, Sendable { case create, update }
    public let bodyId: CADID
    public let disposition: Disposition
    public let provenanceKey: String
    let sweepCaps: SweepCapKeys?
    public init(_ id: CADID, _ disposition: Disposition, _ key: String) {
        self.init(id, disposition, key, sweepCaps: nil)
    }
    init(_ id: CADID, _ disposition: Disposition, _ key: String, sweepCaps: SweepCapKeys?) {
        bodyId = id
        self.disposition = disposition
        provenanceKey = key
        self.sweepCaps = sweepCaps
    }
    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["bodyId", "disposition", "provenanceKey", "sweepCaps"])
        self.init(try object.decode(CADID.self, forKey: "bodyId"),
                  try object.decode(Disposition.self, forKey: "disposition"),
                  try object.decode(String.self, forKey: "provenanceKey"),
                  sweepCaps: try object.decodeIfPresent(SweepCapKeys.self, forKey: "sweepCaps"))
        guard provenanceKey.isProvenanceKey else { throw SketchError.invalid("Invalid body provenance key.") }
    }
}

public struct Feature: Identifiable, Codable, Equatable, Sendable {
    public static let loftSectionCount = 2...8
    public static let loftWallThicknessRange = 0.001...100_000.0
    public static let booleanToolLimit = 32

    public enum Parameters: Equatable, Sendable {
        case sketch(SketchParameters), extrude(ExtrudeParameters), revolve(RevolveParameters), hole(HoleParameters)
        case loft, hollowLoft(wallThickness: Double), sweep(SweepParameters)
        case boolean(BooleanOperation, keepTool: Bool = false)
        case fillet(Double), chamfer(Double), shell(ShellParameters), draft(DraftParameters)
        case variableFillet(VariableFilletParameters)
        case twoDistanceChamfer(TwoDistanceChamferParameters), distanceAngleChamfer(DistanceAngleChamferParameters)
        case transform(RigidTransform)
        case bodyPattern(BodyPatternParameters), bodyMirror(BodyMirrorParameters), bodySplit(BodySplitParameters)
        case importSTEP(String, [ImportedPart])
        public var title: String {
            switch self {
            case .sketch: return "Sketch"
            case .extrude(let p): return p.mode == .cut ? "Cut" : "Extrude"
            case .revolve: return "Revolve"
            case .loft, .hollowLoft: return "Loft"
            case .sweep: return "Sweep"
            case .hole: return "Hole"
            case .boolean(let operation, _): return "Boolean \(operation.title)"
            case .fillet, .variableFillet: return "Fillet"
            case .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: return "Chamfer"
            case .shell: return "Shell"
            case .draft: return "Draft Faces"
            case .transform: return "Move / Rotate"
            case .bodyPattern: return "Body Pattern"
            case .bodyMirror: return "Mirror Body"
            case .bodySplit: return "Split Body"
            case .importSTEP: return "Import STEP"
            }
        }

        public var isLoft: Bool {
            switch self {
            case .loft, .hollowLoft: true
            default: false
            }
        }

        public var loftWallThickness: Double? {
            guard case .hollowLoft(let thickness) = self else { return nil }
            return thickness
        }
    }
    public let id: CADID
    public var name: String
    public var enabled: Bool
    public var inputs: [FeatureInput]
    public var parameters: Parameters
    public var expressions: [FeatureExpression]
    public var outputs: [FeatureOutput]
    public private(set) var requiresExplicitTangentEdges = true

    public var sketchPlaneInputs: [FeatureInput] {
        Array(inputs.prefix { !$0.isProjectedEdge })
    }

    public var projectedEdgeInputs: [FeatureInput] {
        inputs.filter(\.isProjectedEdge)
    }

    public var booleanTools: [BodyVersion] {
        guard case .boolean = parameters else { return [] }
        return inputs.dropFirst().compactMap { input in
            if case .tool(let version) = input { return version }
            return nil
        }
    }

    public var isMidplaneSketch: Bool {
        guard case .sketch = parameters else { return false }
        let supports = sketchPlaneInputs
        guard supports.count == 2 else { return false }
        return supports.allSatisfy {
            if case .face = $0 { return true }
            return false
        }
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
        guard supports.count == 3 else { return false }
        return supports.allSatisfy {
            if case .vertex = $0 { return true }
            return false
        }
    }

    public init(_ parameters: Parameters, inputs: [FeatureInput], name: String? = nil, id: CADID = CADID(),
                enabled: Bool = true, outputs: [FeatureOutput] = [], expressions: [FeatureExpression] = []) {
        self.id = id; self.name = name ?? parameters.title; self.enabled = enabled
        self.inputs = inputs; self.parameters = parameters; self.outputs = outputs; self.expressions = expressions
    }

    mutating func preserveLegacyTangentEdges(from previous: Feature?) {
        requiresExplicitTangentEdges = true
        guard let previous, !previous.requiresExplicitTangentEdges, inputs.first == previous.inputs.first else { return }
        switch (parameters, previous.parameters) {
        case (.fillet, .fillet), (.chamfer, .chamfer):
            requiresExplicitTangentEdges = edgeKeys != previous.edgeKeys
        default: break
        }
    }

    private var edgeKeys: Set<String> {
        Set(inputs.compactMap { if case .edge(_, let key) = $0 { key } else { nil } })
    }

    func validatedBooleanInputs() throws -> (target: BodyVersion, tools: [BodyVersion]) {
        guard case .target(let target)? = inputs.first else {
            throw GeometryFailure(.invalidInput, "Choose a target body for the Boolean.", fields: .target)
        }
        guard (1...Self.booleanToolLimit).contains(inputs.count - 1) else {
            throw GeometryFailure(.invalidInput, "Choose between 1 and \(Self.booleanToolLimit) tool bodies.", fields: .tool)
        }
        var bodies: Set<CADID> = [target.bodyId]
        var tools: [BodyVersion] = []
        for (index, input) in inputs.dropFirst().enumerated() {
            guard case .tool(let tool) = input, bodies.insert(tool.bodyId).inserted else {
                throw GeometryFailure(.invalidInput, "Choose a distinct body for tool \(index + 1).",
                                      fields: .tool, inputIndex: index)
            }
            tools.append(tool)
        }
        return (target, tools)
    }

    func validatedHoleInputs(_ parameters: HoleParameters)
        throws -> (target: BodyVersion, entry: String, end: (version: BodyVersion, key: String)?, sketch: CADID?) {
        guard case .target(let target)? = inputs.first else {
            throw ModelInputError("Select a body for the hole.", fields: .target)
        }
        guard case .face(let owner, let entry)? = inputs.dropFirst().first, owner == target else {
            throw ModelInputError("Select a planar face on the target body.", fields: .support)
        }
        var tail = inputs.dropFirst(2)
        let sketch: CADID?
        if parameters.sketchCenters != nil {
            guard case .profile(let id)? = tail.last else {
                throw ModelInputError("Choose a sketch for the hole centers.", fields: .profile)
            }
            sketch = id
            tail.removeLast()
        } else {
            sketch = nil
        }
        if parameters.depth == .toFace {
            guard tail.count == 1, case .face(let version, let key)? = tail.first, key.isProvenanceKey else {
                throw ModelInputError("Choose a persistent planar end face for the hole.", fields: .endFace)
            }
            return (target, entry, (version, key), sketch)
        }
        guard tail.isEmpty else {
            throw ModelInputError("An end face requires the To Face hole depth.", fields: .endFace)
        }
        return (target, entry, nil, sketch)
    }

    func validatedVariableFilletInputs() throws -> (target: BodyVersion, edge: String) {
        guard case .target(let target)? = inputs.first else {
            throw ModelInputError("Choose the body to fillet.", fields: .target)
        }
        guard inputs.count == 2, case .edge(let owner, let edge) = inputs[1], owner == target, edge.isProvenanceKey else {
            throw ModelInputError("Choose one edge on the body to start the fillet.", fields: .edges)
        }
        return (target, edge)
    }

    func validatedFaceChamferInputs() throws -> (target: BodyVersion, face: String, edges: [String]) {
        guard case .target(let target)? = inputs.first else {
            throw ModelInputError("Choose the body to chamfer.", fields: .target)
        }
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
        guard loftWallThicknessRange.contains(thickness) else {
            throw ModelInputError("Enter a loft wall thickness from 0.001 to 100,000 mm.", fields: .amount)
        }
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

    func validatedLoftProfiles() throws -> [CADID] {
        guard Self.loftSectionCount.contains(inputs.count) else {
            throw GeometryFailure(.invalidInput, "Choose 2 to 8 sketch sections for the loft.", fields: .profile)
        }
        var seen: Set<CADID> = []
        return try inputs.map { input in
            guard case .profile(let id) = input, seen.insert(id).inserted else {
                throw GeometryFailure(.invalidInput, "Choose a different sketch for each loft section.", fields: .profile)
            }
            return id
        }
    }

    func validatedDraftInputs() throws -> (target: BodyVersion, neutral: String, walls: [String]) {
        guard case .target(let target)? = inputs.first else {
            throw GeometryFailure(.invalidInput, "Select a body for Draft Faces.", fields: .target)
        }
        guard case .face(let owner, let neutral)? = inputs.dropFirst().first, owner == target, neutral.isProvenanceKey else {
            throw GeometryFailure(.invalidInput, "Select a neutral face on the target body.", fields: .support)
        }
        guard inputs.count >= 3 else {
            throw GeometryFailure(.invalidInput, "Select at least one wall face to draft.", fields: .faces)
        }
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

    func validatedAlignmentInputs(for kind: RigidTransform.FaceAlignment.ReferenceKind) throws
        -> (moving: BodyVersion, movingKey: String, fixed: BodyVersion, fixedKey: String) {
        func reference(_ input: FeatureInput?) -> (BodyVersion, String)? {
            switch (kind, input) {
            case (.planarFace, .face(let version, let key)?), (.circularEdge, .edge(let version, let key)?):
                return key.isProvenanceKey ? (version, key) : nil
            default:
                return nil
            }
        }
        guard case .target(let moving)? = inputs.first else {
            throw GeometryFailure(.invalidInput, "Select the body to move.", fields: .target)
        }
        let label = kind == .planarFace ? "planar face" : "circular edge"
        guard let (owner, movingKey) = reference(inputs.dropFirst().first), owner == moving else {
            throw GeometryFailure(.invalidInput, "Select a \(label) on the moving body.",
                                  fields: kind == .planarFace ? .faces : .edges)
        }
        guard inputs.count == 3, let (fixed, fixedKey) = reference(inputs[2]), fixed.bodyId != moving.bodyId else {
            throw GeometryFailure(.invalidInput, "Select a \(label) on a different body.", fields: .support)
        }
        return (moving, movingKey, fixed, fixedKey)
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["id", "type", "name", "enabled", "inputs", "parameters", "outputs", "expressions"])
        id = try object.decode(CADID.self, forKey: "id")
        name = try object.decode(String.self, forKey: "name")
        enabled = try object.decode(Bool.self, forKey: "enabled")
        inputs = try object.decode([FeatureInput].self, forKey: "inputs")
        outputs = try object.decode([FeatureOutput].self, forKey: "outputs")
        expressions = try object.decodeIfPresent([FeatureExpression].self, forKey: "expressions") ?? []
        let body = try object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
        let type = try object.decode(String.self, forKey: "type")
        switch type {
        case "sketch": parameters = .sketch(try object.decode(SketchParameters.self, forKey: "parameters"))
        case "extrude": parameters = .extrude(try object.decode(ExtrudeParameters.self, forKey: "parameters"))
        case "revolve": parameters = .revolve(try object.decode(RevolveParameters.self, forKey: "parameters"))
        case "loft":
            try body.requireKeys(["wallThickness"])
            if body.contains("wallThickness") {
                let thickness = try body.decode(Double.self, forKey: "wallThickness")
                try Self.validateLoftWallThickness(thickness)
                parameters = .hollowLoft(wallThickness: thickness)
            } else {
                parameters = .loft
            }
        case "sweep": parameters = .sweep(try object.decode(SweepParameters.self, forKey: "parameters"))
        case "hole": parameters = .hole(try object.decode(HoleParameters.self, forKey: "parameters"))
        case "shell": parameters = .shell(try object.decode(ShellParameters.self, forKey: "parameters"))
        case "draft": parameters = .draft(try object.decode(DraftParameters.self, forKey: "parameters"))
        case "transform": parameters = .transform(try object.decode(RigidTransform.self, forKey: "parameters"))
        case "bodyPattern": parameters = .bodyPattern(try object.decode(BodyPatternParameters.self, forKey: "parameters"))
        case "bodyMirror": parameters = .bodyMirror(try object.decode(BodyMirrorParameters.self, forKey: "parameters"))
        case "bodySplit": parameters = .bodySplit(try object.decode(BodySplitParameters.self, forKey: "parameters"))
        case "boolean":
            try body.requireKeys(["operation", "keepTool"])
            let keepTool = body.contains("keepTool") ? try body.decode(Bool.self, forKey: "keepTool") : false
            parameters = .boolean(try body.decode(BooleanOperation.self, forKey: "operation"), keepTool: keepTool)
        case "chamfer", "fillet":
            let amountKey: WireKey = type == "fillet" ? "radius" : "distance"
            var keys: Set<String> = [amountKey.stringValue, "explicitTangentEdges"]
            let variableFilletKeys: [WireKey] = ["endRadius", "startVertexKey", "endVertexKey"]
            if type == "chamfer" { keys.formUnion(["otherDistance", "angle"]) }
            else { keys.formUnion(variableFilletKeys.map(\.stringValue)) }
            try body.requireKeys(keys)
            let amount = try body.decode(Double.self, forKey: amountKey)
            guard (0.001...100_000).contains(amount) else {
                throw SketchError.invalid("Invalid \(type) \(amountKey.stringValue).")
            }
            requiresExplicitTangentEdges = body.contains("explicitTangentEdges")
            if requiresExplicitTangentEdges, try !body.decode(Bool.self, forKey: "explicitTangentEdges") {
                throw SketchError.invalid("The explicit tangent edge marker must be true.")
            }
            if type == "fillet", variableFilletKeys.contains(where: body.contains) {
                parameters = .variableFillet(try .init(startRadius: amount, endRadius: body.decode(Double.self, forKey: "endRadius"),
                                                       startVertexKey: body.decode(String.self, forKey: "startVertexKey"),
                                                       endVertexKey: body.decode(String.self, forKey: "endVertexKey")))
                break
            }
            switch (body.contains("otherDistance"), body.contains("angle")) {
            case (true, true):
                throw SketchError.invalid("Choose either a second chamfer distance or a chamfer angle.")
            case (true, false):
                guard requiresExplicitTangentEdges else { throw SketchError.invalid("A two-distance chamfer requires explicit tangent edges.") }
                parameters = .twoDistanceChamfer(try .init(
                    distance: amount, otherDistance: body.decode(Double.self, forKey: "otherDistance")))
            case (false, true):
                guard requiresExplicitTangentEdges else { throw SketchError.invalid("A distance-and-angle chamfer requires explicit tangent edges.") }
                parameters = .distanceAngleChamfer(try .init(distance: amount, angle: body.decode(Double.self, forKey: "angle")))
            case (false, false):
                parameters = type == "fillet" ? .fillet(amount) : .chamfer(amount)
            }
        case "importSTEP":
            try body.requireKeys(["sourceName", "solids"])
            parameters = .importSTEP(try body.decode(String.self, forKey: "sourceName"),
                                     try body.decode([ImportedPart].self, forKey: "solids"))
        default: throw SketchError.invalid("Unsupported feature type in version 1 package.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(id, forKey: "id"); try object.encode(name, forKey: "name")
        try object.encode(enabled, forKey: "enabled"); try object.encode(inputs, forKey: "inputs")
        try object.encode(outputs, forKey: "outputs")
        if !expressions.isEmpty { try object.encode(expressions, forKey: "expressions") }
        switch parameters {
        case .sketch(let p):
            try object.encode("sketch", forKey: "type"); try object.encode(p, forKey: "parameters")
        case .extrude(let p):
            try object.encode("extrude", forKey: "type"); try object.encode(p, forKey: "parameters")
        case .revolve(let p):
            try object.encode("revolve", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .loft, .hollowLoft:
            try object.encode("loft", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encodeIfPresent(parameters.loftWallThickness, forKey: "wallThickness")
        case .sweep(let p):
            try object.encode("sweep", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .hole(let p):
            try object.encode("hole", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .shell(let p):
            try object.encode("shell", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .draft(let p):
            try object.encode("draft", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .transform(let p):
            try object.encode("transform", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .bodyPattern(let p):
            try object.encode("bodyPattern", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .bodyMirror(let p):
            try object.encode("bodyMirror", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .bodySplit(let p):
            try object.encode("bodySplit", forKey: "type")
            try object.encode(p, forKey: "parameters")
        case .boolean(let operation, let keepTool):
            try object.encode("boolean", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(operation, forKey: "operation")
            if keepTool { try body.encode(keepTool, forKey: "keepTool") }
        case .chamfer(let distance):
            try object.encode("chamfer", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(distance, forKey: "distance")
            if requiresExplicitTangentEdges { try body.encode(true, forKey: "explicitTangentEdges") }
        case .twoDistanceChamfer(let chamfer):
            try object.encode("chamfer", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(chamfer.distance, forKey: "distance")
            try body.encode(chamfer.otherDistance, forKey: "otherDistance")
            try body.encode(true, forKey: "explicitTangentEdges")
        case .distanceAngleChamfer(let chamfer):
            try object.encode("chamfer", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(chamfer.distance, forKey: "distance")
            try body.encode(chamfer.angle, forKey: "angle")
            try body.encode(true, forKey: "explicitTangentEdges")
        case .fillet(let radius):
            try object.encode("fillet", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(radius, forKey: "radius")
            if requiresExplicitTangentEdges { try body.encode(true, forKey: "explicitTangentEdges") }
        case .variableFillet(let fillet):
            try object.encode("fillet", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(fillet.startRadius, forKey: "radius")
            try body.encode(fillet.endRadius, forKey: "endRadius")
            try body.encode(fillet.startVertexKey, forKey: "startVertexKey")
            try body.encode(fillet.endVertexKey, forKey: "endVertexKey")
            if requiresExplicitTangentEdges { try body.encode(true, forKey: "explicitTangentEdges") }
        case .importSTEP(let name, let parts):
            try object.encode("importSTEP", forKey: "type")
            var body = object.nestedContainer(keyedBy: WireKey.self, forKey: "parameters")
            try body.encode(name, forKey: "sourceName"); try body.encode(parts, forKey: "solids")
        }
    }
}

public struct BodyRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: CADID
    public var name: String
    public var visible: Bool
    public init(id: CADID, name: String, visible: Bool = true) { self.id = id; self.name = name; self.visible = visible }
    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["id", "name", "visible"])
        self.init(id: try object.decode(CADID.self, forKey: "id"), name: try object.decode(String.self, forKey: "name"),
                  visible: try object.decode(Bool.self, forKey: "visible"))
    }
}

public enum LengthUnit: String, CaseIterable, Codable, Sendable {
    case mm, cm, m, inch = "in"
    public var multiplier: Double {
        switch self {
        case .mm: return 1
        case .cm: return 10
        case .m: return 1000
        case .inch: return 25.4
        }
    }
}

public extension String {
    var isProvenanceKey: Bool { !isEmpty && utf8.count <= 256 && utf8.allSatisfy { (0x21...0x7E).contains($0) } }
}
