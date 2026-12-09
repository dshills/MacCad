import Foundation
import simd

public struct SketchTrim: Equatable, Sendable {
    public let removed: Curve
    public let releasedConstraints: [SketchConstraint]
    fileprivate let source: SketchEntity
    fileprivate let cursor: Point2
    fileprivate let fragments: [Fragment]

    fileprivate struct Fragment: Equatable, Sendable {
        let curve: Curve
        let keepsStart: Bool
        let keepsEnd: Bool
    }
}

public struct SketchTrimPlan: Sendable {
    fileprivate let source: SketchEntity
    fileprivate let stops: [Double]
    fileprivate let parameterTolerance: Double
    fileprivate let coordinateSpace: SketchCoordinateSpace
    fileprivate let constraints: [SketchConstraint]

    public func preview(near cursor: Point2) throws -> SketchTrim {
        let curve = source.curve
        let closed = curve.kind == .circle
        let picked = curve.closestTrimParameter(to: cursor)
        guard !stops.contains(where: {
            let distance = abs($0 - picked)
            return distance <= parameterTolerance || (closed && 1 - distance <= parameterTolerance)
        }) else {
            throw SketchError.invalid("Click the span away from the intersection.")
        }

        let start = stops.last(where: { $0 < picked }) ?? (closed ? stops[stops.count - 1] - 1 : 0)
        let end = stops.first(where: { $0 > picked }) ?? (closed ? stops[0] + 1 : 1)
        let fragments: [SketchTrim.Fragment]
        if closed {
            fragments = [.init(curve: curve.trimmed(from: end, to: start + 1), keepsStart: false, keepsEnd: false)]
        } else {
            var remaining: [SketchTrim.Fragment] = []
            if start > 0 { remaining.append(.init(curve: curve.trimmed(from: 0, to: start), keepsStart: true, keepsEnd: false)) }
            if end < 1 { remaining.append(.init(curve: curve.trimmed(from: end, to: 1), keepsStart: false, keepsEnd: true)) }
            fragments = remaining
        }
        guard fragments.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The trim would leave a span below the minimum sketch size.")
        }
        let released = constraints.filter { constraint in
            constraint.refs.contains { reference in
                guard reference.entityId == source.id else { return false }
                switch reference.role {
                case .start: return !fragments.contains(where: \.keepsStart)
                case .end: return !fragments.contains(where: \.keepsEnd)
                case .entity:
                    return fragments.count > 1 || [.length, .equalLength, .midpoint].contains(constraint.kind)
                case .control1, .control2: return true
                case .center, .origin: return false
                }
            }
        }
        return SketchTrim(removed: curve.trimmed(from: start, to: end), releasedConstraints: released,
                          source: source, cursor: cursor, fragments: fragments)
    }
}

public struct SketchExtend: Equatable, Sendable {
    public let added: Curve
    public let endpoint: SketchRef.Role
    public let releasedConstraints: [SketchConstraint]
    public let boundaryEndpoint: SketchRef?

    public var sourceID: CADID { source.id }

    fileprivate let source: SketchEntity
    fileprivate let boundaries: [SketchEntity]
    fileprivate let replacement: Curve
}

public extension SketchDraft {
    func trimPlan(for entity: CADID) throws -> SketchTrimPlan {
        guard let source = entities.first(where: { $0.id == entity }), source.curve.isValid(in: coordinateSpace) else {
            throw SketchError.invalid("Select a sketch curve to trim.")
        }
        let curve = source.curve
        let support = curve.trimSupport
        let parameterTolerance = SketchSolver.linearTolerance / curve.trimLength
        let closed = curve.kind == .circle
        var intersections: [Double] = []
        for other in entities where other.id != entity && other.curve.isValid(in: coordinateSpace) {
            let boundary = other.curve.trimSupport
            if case .spline(let first) = support, case .spline(let second) = boundary {
                // Retain each intersection's parameter on the actual segment.
                intersections += try first.intersectionParameters(with: second).map(\.first)
            } else {
                for point in try support.intersections(with: boundary) {
                    if let parameter = curve.trimParameter(at: point), other.curve.trimParameter(at: point) != nil {
                        intersections.append(parameter)
                    }
                }
            }
        }
        var stops: [Double] = []
        for value in intersections.sorted() {
            if !closed, value <= parameterTolerance || value >= 1 - parameterTolerance { continue }
            if value - (stops.last ?? -.infinity) > parameterTolerance { stops.append(value) }
        }
        if closed, stops.count > 1, let first = stops.first, let last = stops.last,
           1 - last + first <= parameterTolerance {
            stops.removeLast()
        }
        guard stops.count >= (closed ? 2 : 1) else {
            throw SketchError.invalid(closed ? "A circle needs two distinct intersections to trim."
                                            : "The curve needs an intersection between its endpoints to trim.")
        }
        return SketchTrimPlan(source: source, stops: stops, parameterTolerance: parameterTolerance,
                              coordinateSpace: coordinateSpace,
                              constraints: constraints.filter { $0.refs.contains { $0.entityId == entity } })
    }

    func previewTrim(_ entity: CADID, near cursor: Point2) throws -> SketchTrim {
        try trimPlan(for: entity).preview(near: cursor)
    }

    /// Returns suggested endpoint coincidences. The solver can accept each compatible joint.
    @discardableResult
    mutating func applyTrim(_ trim: SketchTrim, releasingConstraints: Bool = false) throws -> [SketchConstraint] {
        guard let index = entities.firstIndex(where: { $0.id == trim.source.id }),
              (try? previewTrim(trim.source.id, near: trim.cursor)) == trim else {
            throw SketchError.invalid("The sketch changed. Choose the span to trim again.")
        }
        guard releasingConstraints || trim.releasedConstraints.isEmpty else {
            throw SketchError.invalid("Review the affected constraints before trimming this span.")
        }
        let retained = trim.fragments.enumerated().map { offset, fragment in
            SketchEntity(fragment.curve, construction: trim.source.construction, id: offset == 0 ? trim.source.id : CADID())
        }
        let released = Set(trim.releasedConstraints.map(\.id))
        constraints.removeAll { released.contains($0.id) }
        if retained.count > 1, let last = retained.last {
            let oldEnd = SketchRef(trim.source.id, .end)
            let newEnd = SketchRef(last.id, .end)
            for index in constraints.indices {
                constraints[index].refs = constraints[index].refs.map { $0 == oldEnd ? newEnd : $0 }
            }
        }
        let ends: [SketchRef.Role] = [.start, .end]
        var joints: [SketchConstraint] = []
        for (fragment, replacement) in zip(trim.fragments, retained) {
            for role in ends {
                if (role == .start && fragment.keepsStart) || (role == .end && fragment.keepsEnd) { continue }
                guard let point = replacement.curve.point(role) else { continue }
                let adjacent = entities.lazy.filter { $0.id != trim.source.id }.flatMap { other in
                    ends.compactMap { end in other.curve.point(end).map { (SketchRef(other.id, end), $0) } }
                }.first { simd_distance($0.1, point) <= SketchSolver.linearTolerance }
                if let adjacent {
                    joints.append(SketchConstraint(.coincident, [SketchRef(replacement.id, role), adjacent.0]))
                }
            }
        }
        entities.replaceSubrange(index...index, with: retained)
        return joints
    }

    func previewExtend(_ entity: CADID, endpoint: SketchRef.Role) throws -> SketchExtend {
        guard let source = entities.first(where: { $0.id == entity }), source.curve.isValid(in: coordinateSpace),
              let ray = SketchExtensionRay(source.curve, from: endpoint), let origin = source.curve.point(endpoint) else {
            throw SketchError.invalid("Choose the start or end of a line or arc to extend.")
        }
        let affected = constraints.filter { $0.refs.contains { $0.entityId == entity } }
        guard !affected.contains(where: { $0.kind == .lockCurve }) else {
            throw SketchError.invalid("Make the projected edge independent before extending it.")
        }

        let tolerance = SketchSolver.linearTolerance
        let ends: [SketchRef.Role] = [.start, .end]
        let support = source.curve.trimSupport
        var hits: [(travel: Double, boundary: SketchEntity)] = []
        var overlap = Double.infinity
        var fullTurn = false
        var tangent = false

        for other in entities where other.id != entity && other.curve.isValid(in: coordinateSpace) {
            if ends.contains(where: { role in other.curve.point(role).map { simd_distance($0, origin) <= tolerance } == true }) {
                throw SketchError.invalid("The selected endpoint already meets another curve.")
            }
            if let interval = ray.coincidentInterval(of: other.curve) {
                if interval.contains(0) || abs(interval.upperBound) <= tolerance {
                    throw SketchError.invalid("The selected endpoint already meets another curve.")
                }
                if interval.lowerBound > 0 {
                    overlap = min(overlap, interval.lowerBound)
                    if case .arc = ray, interval.lowerBound <= ray.maximumTravel + tolerance {
                        if interval.lowerBound >= ray.maximumTravel - tolerance {
                            fullTurn = true
                        } else {
                            hits.append((interval.lowerBound, other))
                        }
                    }
                }
                continue
            }

            let points: [Point2]
            do { points = try support.intersections(with: other.curve.trimSupport) }
            catch { throw SketchError.invalid("The continuation and another curve overlap within sketch precision.") }
            for point in points {
                guard let parameter = other.curve.trimParameter(at: point) else { continue }
                if simd_distance(point, origin) <= tolerance {
                    throw SketchError.invalid("The selected endpoint already meets another curve.")
                }
                let travel = ray.travel(to: point)
                guard travel > tolerance, travel <= ray.maximumTravel + tolerance else { continue }
                if !ray.crosses(other.curve, at: point, parameter: parameter) {
                    tangent = true
                } else if travel >= ray.maximumTravel - tolerance {
                    fullTurn = true
                } else {
                    hits.append((travel, other))
                }
            }
        }

        guard let travel = hits.map(\.travel).min() else {
            if fullTurn { throw SketchError.invalid("An arc extension cannot make a full turn.") }
            if tangent { throw SketchError.invalid("The continuation needs a crossing boundary. A tangent contact cannot stop it.") }
            throw SketchError.invalid("No boundary crosses this endpoint’s continuation.")
        }
        guard travel <= overlap + tolerance else {
            throw SketchError.invalid("The extension would overlap another curve.")
        }
        let (added, replacement) = ray.curves(continuing: source.curve, endpoint: endpoint, travel: travel)
        guard replacement.isValid(in: coordinateSpace), let destination = replacement.point(endpoint),
              coordinateSpace.contains(destination) else {
            throw SketchError.invalid("The extended curve would exceed the sketch limits.")
        }
        let boundaryIDs = Set(hits.lazy.filter { $0.travel - travel <= tolerance }.map { $0.boundary.id })
        let boundaries = entities.filter { boundaryIDs.contains($0.id) }.sorted { $0.id < $1.id }
        let boundaryEndpoints = boundaries.flatMap { boundary in
            ends.compactMap { role -> SketchRef? in
                guard let point = boundary.curve.point(role), simd_distance(point, destination) <= tolerance else { return nil }
                return SketchRef(boundary.id, role)
            }
        }
        let released = affected.filter { constraint in
            constraint.refs.contains { ref in
                guard ref.entityId == entity else { return false }
                return ref.role == endpoint || (ref.role == .entity && [.length, .equalLength, .midpoint].contains(constraint.kind))
            }
        }
        return SketchExtend(added: added, endpoint: endpoint, releasedConstraints: released,
                            boundaryEndpoint: boundaryEndpoints.count == 1 ? boundaryEndpoints[0] : nil,
                            source: source, boundaries: boundaries, replacement: replacement)
    }

    /// Returns a suggested endpoint coincidence for the solver to accept if compatible.
    @discardableResult
    mutating func applyExtend(_ plan: SketchExtend, releasingConstraints: Bool = false) throws -> [SketchConstraint] {
        guard let index = entities.firstIndex(where: { $0.id == plan.sourceID }),
              (try? previewExtend(plan.sourceID, endpoint: plan.endpoint)) == plan else {
            throw SketchError.invalid("The sketch changed. Choose the endpoint to extend again.")
        }
        guard releasingConstraints || plan.releasedConstraints.isEmpty else {
            throw SketchError.invalid("Review the affected constraints before extending this endpoint.")
        }
        let released = Set(plan.releasedConstraints.map(\.id))
        constraints.removeAll { released.contains($0.id) }
        entities[index] = SketchEntity(plan.replacement, construction: plan.source.construction, id: plan.sourceID)
        return plan.boundaryEndpoint.map { [SketchConstraint(.coincident, [SketchRef(plan.sourceID, plan.endpoint), $0])] } ?? []
    }
}

private enum SketchExtensionRay {
    case line(origin: Point2, direction: Point2)
    case arc(center: Point2, radius: Double, angle: Double, direction: Double, maximumTravel: Double)

    init?(_ curve: Curve, from endpoint: SketchRef.Role) {
        guard endpoint == .start || endpoint == .end else { return nil }
        switch curve {
        case .line(let start, let end):
            self = endpoint == .start ? .line(origin: start, direction: simd_normalize(start - end))
                : .line(origin: end, direction: simd_normalize(end - start))
        case .arc(let center, let radius, let angle, let sweep):
            let forward = sweep > 0 ? 1.0 : -1.0
            self = .arc(center: center, radius: radius, angle: endpoint == .start ? angle : angle + sweep,
                        direction: endpoint == .start ? -forward : forward, maximumTravel: radius * (2 * .pi - abs(sweep)))
        case .circle, .spline:
            return nil
        }
    }

    var maximumTravel: Double {
        if case .arc(_, _, _, _, let distance) = self { return distance }
        return .infinity
    }

    func travel(to point: Point2) -> Double {
        switch self {
        case .line(let origin, let direction):
            return simd_dot(point - origin, direction)
        case .arc(let center, let radius, let angle, let direction, _):
            let delta = point - center
            return radius * Curve.positiveAngle(direction * (atan2(delta.y, delta.x) - angle))
        }
    }

    func coincidentInterval(of curve: Curve) -> ClosedRange<Double>? {
        switch self {
        case .line(let origin, let direction):
            let points: [Point2]
            switch curve {
            case .line(let a, let b): points = [a, b]
            case .spline(let a, let b, let c, let d): points = [a, b, c, d]
            case .arc, .circle: return nil
            }
            let normal = Point2(-direction.y, direction.x)
            let relative = points.map { $0 - origin }
            guard relative.allSatisfy({
                abs(simd_dot($0, normal)) <= 32 * Double.ulpOfOne * max(1, simd_length($0))
            }) else { return nil }
            let projected = relative.map { simd_dot($0, direction) }
            let polynomial = BernsteinPolynomial(projected)
            let extrema = ([0.0, 1] + polynomial.derivative.roots).map { polynomial.value(at: $0) }
            guard let first = extrema.min(), let last = extrema.max() else { return nil }
            return first...last
        case .arc(let center, let radius, let angle, let direction, _):
            switch curve {
            case .circle(let origin, let r):
                return Self.sameCircle(center, radius, origin, r) ? 0...(2 * .pi * radius) : nil
            case .arc(let origin, let r, let start, let sweep):
                guard Self.sameCircle(center, radius, origin, r) else { return nil }
                let entry = (sweep > 0) == (direction > 0) ? start : start + sweep
                let progress = Curve.positiveAngle(direction * (entry - angle))
                let turn = 2 * Double.pi
                let first = progress + abs(sweep) >= turn ? progress - turn : progress
                return (radius * first)...(radius * (first + abs(sweep)))
            case .line, .spline:
                return nil
            }
        }
    }

    private static func sameCircle(_ first: Point2, _ a: Double, _ second: Point2, _ b: Double) -> Bool {
        let roundoff = 32 * Double.ulpOfOne * max(1, a, b, simd_length(first), simd_length(second))
        return simd_distance(first, second) <= roundoff && abs(a - b) <= roundoff
    }

    func crosses(_ curve: Curve, at point: Point2, parameter: Double) -> Bool {
        let tangent: Point2
        switch self {
        case .line(_, let direction):
            if case .line = curve { return true }
            tangent = direction
        case .arc(let center, _, _, _, _):
            let radial = simd_normalize(point - center)
            tangent = Point2(-radial.y, radial.x)
        }
        let other: Point2
        var spline: TrimSpline?
        switch curve {
        case .line(let start, let end):
            other = end - start
        case .circle(let center, _), .arc(let center, _, _, _):
            let radial = point - center
            other = Point2(-radial.y, radial.x)
        case .spline(let a, let b, let c, let d):
            spline = TrimSpline(a, b, c, d)
            let remaining = 1 - parameter
            other = (b - a) * (remaining * remaining) + (c - b) * (2 * remaining * parameter) + (d - c) * (parameter * parameter)
        }
        let length = simd_length(other)
        let normal = Point2(-tangent.y, tangent.x)
        if length > 0, abs(simd_dot(other / length, normal)) > SketchSolver.angularTolerance { return true }
        guard let spline, parameter > 0, parameter < 1 else { return false }

        // An interior stationary contact can still cross the continuation
        // when the first nonzero derivative of its implicit equation is odd.
        let coefficients: [Double]
        switch self {
        case .line(let origin, _):
            coefficients = spline.poles.map { simd_dot($0 - origin, normal) }
        case .arc(let center, let radius, _, _, _):
            coefficients = spline.squaredDistanceCoefficients(to: center).map { $0 - radius * radius }
        }
        var derivative = BernsteinPolynomial(coefficients)
        for order in 1..<coefficients.count {
            derivative = derivative.derivative
            let scale = derivative.coefficients.map(abs).max() ?? 0
            if abs(derivative.value(at: parameter)) > 64 * Double.ulpOfOne * scale {
                return order > 1 && !order.isMultiple(of: 2)
            }
        }
        return false
    }

    func curves(continuing curve: Curve, endpoint: SketchRef.Role, travel: Double) -> (added: Curve, replacement: Curve) {
        switch (self, curve) {
        case (.line(let origin, let direction), .line(let start, let end)):
            let destination = origin + travel * direction
            return (.line(origin, destination), endpoint == .start ? .line(destination, end) : .line(start, destination))
        case (.arc(let center, let radius, let angle, let direction, _), .arc(_, _, let start, let sweep)):
            let change = direction * travel / radius
            let replacement: Curve = endpoint == .start
                ? .arc(center: center, radius: radius, startAngle: start + change, sweep: sweep - change)
                : .arc(center: center, radius: radius, startAngle: start, sweep: sweep + change)
            return (.arc(center: center, radius: radius, startAngle: angle, sweep: change), replacement)
        default:
            preconditionFailure("The continuation belongs to its source curve.")
        }
    }
}

private extension Curve {
    var trimLength: Double {
        switch self {
        case .line(let a, let b): simd_distance(a, b)
        case .arc(_, let radius, _, let sweep): radius * abs(sweep)
        case .circle(_, let radius): 2 * .pi * radius
        case .spline(let a, let b, let c, let d):
            simd_distance(a, b) + simd_distance(b, c) + simd_distance(c, d)
        }
    }

    var trimSupport: TrimSupport {
        switch self {
        case .line(let a, let b): .line(a, b - a)
        case .arc(let center, let radius, _, _), .circle(let center, let radius): .circle(center, radius)
        case .spline(let a, let b, let c, let d): .spline(TrimSpline(a, b, c, d))
        }
    }

    func trimParameter(at point: Point2) -> Double? {
        let tolerance = SketchSolver.linearTolerance
        if let start = self.point(.start), simd_distance(start, point) <= tolerance { return 0 }
        if let end = self.point(.end), simd_distance(end, point) <= tolerance { return 1 }
        if case .spline(let a, let b, let c, let d) = self {
            let spline = TrimSpline(a, b, c, d)
            let parameter = spline.closestParameter(to: point)
            return simd_distance(point, spline.point(at: parameter)) <= tolerance ? parameter : nil
        }
        let parameter = trimParameter(for: point)
        return (0...1).contains(parameter) ? parameter : nil
    }

    func closestTrimParameter(to point: Point2) -> Double {
        let parameter = trimParameter(for: point)
        if (0...1).contains(parameter) { return parameter }
        if case .line = self { return min(1, max(0, parameter)) }
        guard let start = self.point(.start), let end = self.point(.end) else { return 0 }
        return simd_distance(point, start) <= simd_distance(point, end) ? 0 : 1
    }

    func trimParameter(for point: Point2) -> Double {
        switch self {
        case .line(let a, let b):
            let tangent = b - a
            return simd_dot(point - a, tangent) / simd_length_squared(tangent)
        case .arc(let center, _, let start, let sweep):
            let delta = point - center
            let angle = atan2(delta.y, delta.x)
            return Self.positiveAngle(sweep > 0 ? angle - start : start - angle) / abs(sweep)
        case .circle(let center, _):
            let delta = point - center
            return Self.positiveAngle(atan2(delta.y, delta.x)) / (2 * .pi)
        case .spline(let a, let b, let c, let d):
            return TrimSpline(a, b, c, d).closestParameter(to: point)
        }
    }

    func trimmed(from start: Double, to end: Double) -> Curve {
        switch self {
        case .line(let a, let b): return .line(a + (b - a) * start, a + (b - a) * end)
        case .arc(let center, let radius, let angle, let sweep):
            return .arc(center: center, radius: radius, startAngle: Self.positiveAngle(angle + sweep * start),
                        sweep: sweep * (end - start))
        case .circle(let center, let radius):
            return .arc(center: center, radius: radius, startAngle: Self.positiveAngle(2 * .pi * start),
                        sweep: 2 * .pi * (end - start))
        case .spline(let a, let b, let c, let d):
            let (prefix, _) = TrimSpline(a, b, c, d).split(at: end)
            let (_, fragment) = prefix.split(at: start / end)
            return .spline(start: fragment.a, control1: fragment.b, control2: fragment.c, end: fragment.d)
        }
    }
}

private enum TrimSupport {
    // Trim parameters subsequently bound both supporting curves.
    case line(Point2, Point2)
    case circle(Point2, Double)
    case spline(TrimSpline)

    func intersections(with other: TrimSupport) throws -> [Point2] {
        switch (self, other) {
        case (.line(let a, let first), .line(let b, let second)):
            let u = simd_normalize(first), v = simd_normalize(second)
            let determinant = u.x * v.y - u.y * v.x
            guard abs(determinant) > 1e-12 else { return [] }
            let delta = b - a
            return [a + u * ((delta.x * v.y - delta.y * v.x) / determinant)]
        case (.line(let origin, let span), .circle(let center, let radius)),
             (.circle(let center, let radius), .line(let origin, let span)):
            let length = simd_length(span)
            let direction = span / length
            let relative = center - origin
            let left = span.x * relative.y, right = span.y * relative.x
            let signedOffset = (left - right) / length
            let offset = abs(signedOffset)
            let gap = radius - offset
            // Determine the gap before reconstructing the foot in sketch
            // coordinates. Near tangency, roundoff in that point can invent
            // two intersections far enough apart to be mistaken for a span.
            let roundoff = 2 * ((left.ulp + right.ulp) / length + max(offset.ulp, radius.ulp))
            guard gap >= -roundoff else { return [] }
            let foot = center - signedOffset * Point2(-direction.y, direction.x)
            guard gap > roundoff else { return [foot] }
            let step = sqrt(gap * (radius + offset))
            return [foot - step * direction, foot + step * direction]
        case (.circle(let a, let r), .circle(let b, let s)):
            let separation = simd_distance(a, b)
            guard separation > 0, separation <= r + s, separation >= abs(r - s) else { return [] }
            let direction = (b - a) / separation
            let offset = ((r - s) * (r + s) + separation * separation) / (2 * separation)
            let foot = a + offset * direction
            let step = sqrt(max(0, (r - offset) * (r + offset)))
            let normal = Point2(-direction.y, direction.x)
            return [foot - step * normal, foot + step * normal]
        case (.spline(let spline), .line(let origin, let span)), (.line(let origin, let span), .spline(let spline)):
            let direction = simd_normalize(span)
            let normal = Point2(-direction.y, direction.x)
            let distances = spline.poles.map { simd_dot($0 - origin, normal) }
            guard distances.contains(where: { abs($0) > 1e-10 }) else {
                let projections = spline.poles.map { simd_dot($0 - origin, direction) }
                if let low = projections.min(), let high = projections.max(),
                   high < 0 || low > simd_length(span) { return [] }
                throw SketchError.invalid("An overlapping line and spline do not define a trim point.")
            }
            return BernsteinPolynomial(distances).roots.map { spline.point(at: $0) }
        case (.spline(let spline), .circle(let center, let radius)),
             (.circle(let center, let radius), .spline(let spline)):
            return spline.intersections(withCircleAt: center, radius: radius)
        case (.spline(let first), .spline(let second)):
            return try first.intersectionParameters(with: second).map { first.point(at: $0.first) }
        }
    }
}

private struct TrimSpline {
    let a: Point2
    let b: Point2
    let c: Point2
    let d: Point2

    init(_ a: Point2, _ b: Point2, _ c: Point2, _ d: Point2) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
    }

    var poles: [Point2] { [a, b, c, d] }

    func split(at parameter: Double) -> (TrimSpline, TrimSpline) {
        func mix(_ p: Point2, _ q: Point2) -> Point2 { p + (q - p) * parameter }
        let ab = mix(a, b), bc = mix(b, c), cd = mix(c, d)
        let left = mix(ab, bc), right = mix(bc, cd)
        let middle = mix(left, right)
        return (.init(a, ab, left, middle), .init(middle, right, cd, d))
    }

    func point(at parameter: Double) -> Point2 {
        if parameter == 0 { return a }
        if parameter == 1 { return d }
        return split(at: parameter).0.d
    }

    func squaredDistanceCoefficients(to point: Point2) -> [Double] {
        let relative = poles.map { $0 - point }
        let cubic = [1.0, 3, 3, 1]
        let sextic = [1.0, 6, 15, 20, 15, 6, 1]
        var result = Array(repeating: 0.0, count: sextic.count)
        // Multiplying two Bernstein terms adds their indices and degrees.
        for i in relative.indices {
            for j in relative.indices {
                let k = i + j
                result[k] += simd_dot(relative[i], relative[j]) * cubic[i] * cubic[j] / sextic[k]
            }
        }
        return result
    }

    func closestParameter(to point: Point2) -> Double {
        // A closest point occurs at an endpoint or a root of the derivative of squared distance.
        let stationary = BernsteinPolynomial(squaredDistanceCoefficients(to: point)).derivative.roots
        var best = 0.0
        var distance = simd_distance_squared(a, point)
        for parameter in stationary + [1] {
            let candidate = simd_distance_squared(self.point(at: parameter), point)
            if candidate < distance {
                distance = candidate
                best = parameter
            }
        }
        return best
    }

    private var bounds: (low: Point2, high: Point2) {
        (poles.reduce(a, simd_min), poles.reduce(a, simd_max))
    }

    func intersections(withCircleAt center: Point2, radius: Double) -> [Point2] {
        let tolerance = SketchSolver.linearTolerance
        var pending = [(self, 0)]
        var points: [Point2] = []
        while let (curve, depth) = pending.popLast() {
            let (low, high) = curve.bounds
            let nearest = simd_clamp(center, low, high)
            let farthest = simd_max(simd_abs(low - center), simd_abs(high - center))
            guard simd_distance(nearest, center) <= radius + tolerance,
                  simd_length(farthest) >= radius - tolerance else { continue }
            // Resolve a small circle against a local control polygon. A global
            // squared-distance polynomial can lose the radius to cancellation.
            if depth == 32 || simd_length(high - low) <= 4 * radius {
                let squared = curve.squaredDistanceCoefficients(to: center).map { $0 - radius * radius }
                points += BernsteinPolynomial(squared).roots.map { curve.point(at: $0) }
            } else {
                let (left, right) = curve.split(at: 0.5)
                pending += [(right, depth + 1), (left, depth + 1)]
            }
        }
        return points
    }

    func intersectionParameters(with other: TrimSpline) throws -> [(first: Double, second: Double)] {
        let overlap = SketchError.invalid("Overlapping or numerically indistinguishable spline spans do not define a trim point.")
        if poles == other.poles || poles.reversed().elementsEqual(other.poles) { throw overlap }
        // Compare the authored coordinates before shifting either curve. A
        // subtractive shift could round distinct control coordinates together.
        if let roots = sharedProjectionIntersections(with: other) { return roots }
        let first = relative(to: a), second = other.relative(to: a)
        let magnitude = (first.poles + second.poles).map { max(abs($0.x), abs($0.y)) }.max() ?? 0
        // Allow for shifting, splitting, and evaluating the local control
        // coordinates. Do not use the much larger sketch snap tolerance to
        // decide whether two curves actually intersect.
        let roundoff = max(16 * magnitude.ulp, 1e-14)

        var pending = [(SplineTrimSpan(first), SplineTrimSpan(second), 0)]
        var intersections: [(first: Double, second: Double)] = []
        var checks = 0
        while let (left, right, depth) = pending.popLast() {
            guard left.curve.hullOverlaps(right.curve, roundoff: roundoff) else { continue }
            checks += 1
            guard checks <= 4_096, depth < 88 else { throw overlap }
            if let roots = try left.curve.graphIntersections(with: right.curve, roundoff: roundoff) {
                intersections += roots.map { (left.parameter($0.0), right.parameter($0.1)) }
                guard intersections.count <= 64 else { throw overlap }
                continue
            }
            if left.curve.hullSize >= right.curve.hullSize {
                let (before, after) = left.split()
                pending += [(after, right, depth + 1), (before, right, depth + 1)]
            } else {
                let (before, after) = right.split()
                pending += [(left, after, depth + 1), (left, before, depth + 1)]
            }
        }

        let firstTolerance = 4 * roundoff / first.hullSize, secondTolerance = 4 * roundoff / second.hullSize
        var distinct: [(first: Double, second: Double)] = []
        for hit in intersections.sorted(by: { ($0.first, $0.second) < ($1.first, $1.second) }) {
            guard !distinct.contains(where: { abs($0.first - hit.first) <= firstTolerance
                && abs($0.second - hit.second) <= secondTolerance }) else { continue }
            guard simd_distance(first.point(at: hit.first), second.point(at: hit.second)) <= 4 * roundoff,
                  distinct.count < 9 else { throw overlap }
            distinct.append(hit)
        }
        return distinct
    }

    private func sharedProjectionIntersections(with other: TrimSpline) -> [(first: Double, second: Double)]? {
        let first = poles, second = other.poles
        for axis in 0..<2 {
            let projected = first.map { $0[axis] }
            let rising = projected[0] < projected[3]
            guard projected[0] != projected[3],
                  zip(projected, projected.dropFirst()).allSatisfy({ rising ? $0 <= $1 : $0 >= $1 }) else { continue }
            let opposite = second.map { $0[axis] }
            let reverse = projected.reversed().elementsEqual(opposite)
            guard projected == opposite || reverse else { continue }
            let aligned = reverse ? Array(second.reversed()) : second
            let difference = zip(first, aligned).map { $0[1 - axis] - $1[1 - axis] }
            // Along an identical monotone projection, equal positions imply
            // equal parameters. The transverse gap is just one cubic. This
            // also preserves higher-order crossings where curvature agrees.
            return BernsteinPolynomial(difference).roots.map { ($0, reverse ? 1 - $0 : $0) }
        }
        return sharedObliqueProjectionIntersections(with: other)
    }

    private func sharedObliqueProjectionIntersections(with other: TrimSpline) -> [(first: Double, second: Double)]? {
        // An oblique projection can also be shared exactly if each pair of
        // corresponding poles differs by a multiple of the same vector.
        // Establish that with exact differences and product residuals, so
        // a near-parallel pair is still handled by the general solver.
        func exactDifference(_ a: Point2, _ b: Point2) -> Point2? {
            let difference = a - b
            let recoveredB = a - difference
            let residual = (a - (difference + recoveredB)) + (recoveredB - b)
            return residual == .zero ? difference : nil
        }
        func crossSign(_ a: Point2, _ b: Point2) -> Int {
            let left = a.x * b.y, right = a.y * b.x
            if left != right { return left < right ? -1 : 1 }
            let leftResidual = (-left).addingProduct(a.x, b.y), rightResidual = (-right).addingProduct(a.y, b.x)
            return leftResidual == rightResidual ? 0 : (leftResidual < rightResidual ? -1 : 1)
        }
        let first = poles, second = other.poles
        let edges = zip(first, first.dropFirst()).compactMap(exactDifference)
        guard edges.count == 3 else { return nil }
        for reversed in [false, true] {
            let aligned = reversed ? Array(second.reversed()) : second
            let differences = zip(first, aligned).compactMap(exactDifference)
            guard differences.count == 4, let normal = differences.first(where: { $0 != .zero }),
                  differences.allSatisfy({ crossSign(normal, $0) == 0 }) else { continue }
            let signs = edges.map { crossSign(normal, $0) }
            guard (signs.contains(1) && !signs.contains(-1)) || (signs.contains(-1) && !signs.contains(1)) else { continue }
            let component = abs(normal.x) >= abs(normal.y) ? 0 : 1
            return BernsteinPolynomial(differences.map { $0[component] }).roots.map { ($0, reversed ? 1 - $0 : $0) }
        }
        return nil
    }

    private func relative(to origin: Point2) -> TrimSpline {
        .init(a - origin, b - origin, c - origin, d - origin)
    }

    private var hullSize: Double {
        let (low, high) = bounds
        return simd_length(high - low)
    }

    private func hullOverlaps(_ other: TrimSpline, roundoff: Double) -> Bool {
        let first = bounds, second = other.bounds
        if first.high.x + roundoff < second.low.x || second.high.x + roundoff < first.low.x
            || first.high.y + roundoff < second.low.y || second.high.y + roundoff < first.low.y { return false }
        // A Bézier lies in its control polygon. Axes normal to the two
        // endpoint chords separate close, nearly parallel spans early.
        for chord in [d - a, other.d - other.a] where simd_length_squared(chord) > 0 {
            let normal = simd_normalize(Point2(-chord.y, chord.x))
            let axis = poles.map { simd_dot($0 - a, normal) }
            let opposite = other.poles.map { simd_dot($0 - a, normal) }
            if axis.max()! + roundoff < opposite.min()! || opposite.max()! + roundoff < axis.min()! { return false }
        }
        return true
    }

    /// Returns nil when a graph cannot certify this pair of parameter spans.
    private func graphIntersections(with other: TrimSpline, roundoff: Double) throws -> [(Double, Double)]? {
        let p = d - a, q = other.d - other.a
        guard simd_length_squared(p) > 0, simd_length_squared(q) > 0 else { return nil }
        let direction = simd_normalize(p), otherDirection = simd_normalize(q)
        let axis = simd_normalize(direction + (simd_dot(direction, otherDirection) < 0 ? -otherDirection : otherDirection))
        guard let first = TrimSplineGraph(self, origin: a, axis: axis),
              let second = TrimSplineGraph(other, origin: a, axis: axis) else { return nil }
        let lower = max(first.start, second.start), upper = min(first.end, second.end)
        guard lower <= upper + roundoff else { return [] }

        func sample(at x: Double) -> TrimGraphSample {
            let t = first.parameter(at: x), u = second.parameter(at: x)
            return .init(x: x, first: t, second: u, gap: first.point(at: t).y - second.point(at: u).y)
        }
        // If the projected intervals just touch, the only possible hit is at their boundary.
        if upper <= lower {
            let hit = sample(at: lower)
            return abs(hit.gap) <= roundoff ? [(first.original(hit.first), second.original(hit.second))] : []
        }

        let distinctSlopes = first.hasDistinctSlopes(from: second)
        if !distinctSlopes {
            guard let left = first.curvatureRange, let right = second.curvatureRange,
                  left.upperBound < right.lowerBound || right.upperBound < left.lowerBound else {
                if first.isHorizontal(within: roundoff), second.isHorizontal(within: roundoff),
                   abs(sample(at: lower).gap) <= roundoff, abs(sample(at: upper).gap) <= roundoff {
                    throw SketchError.invalid("Overlapping spline spans do not define a trim point.")
                }
                return nil
            }
        }
        let start = sample(at: lower), end = sample(at: upper)
        var stops = [start]
        if !distinctSlopes {
            func slopeDifference(_ sample: TrimGraphSample) -> Double {
                first.slope(at: sample.first) - second.slope(at: sample.second)
            }
            // Distinct curvature ranges make the gap strictly convex or
            // concave. Its stationary point separates the two possible roots.
            let firstSlope = slopeDifference(start), lastSlope = slopeDifference(end)
            if firstSlope != 0, lastSlope != 0, firstSlope.sign != lastSlope.sign {
                stops.append(TrimGraphSample.bisect(from: start, to: end, sample: sample, value: slopeDifference))
            }
        }
        stops.append(end)
        var roots = stops.filter { abs($0.gap) <= roundoff }
        for (left, right) in zip(stops, stops.dropFirst()) {
            guard abs(left.gap) > roundoff, abs(right.gap) > roundoff, left.gap.sign != right.gap.sign else { continue }
            roots.append(TrimGraphSample.bisect(from: left, to: right, sample: sample, value: \.gap))
        }
        // All accepted samples lie on the original cubics. Keep their curve
        // parameters instead of projecting a rounded common point back onto both curves.
        return roots.map { (first.original($0.first), second.original($0.second)) }
    }
}

private struct SplineTrimSpan {
    let curve: TrimSpline
    let range: ClosedRange<Double>

    init(_ curve: TrimSpline, range: ClosedRange<Double> = 0...1) {
        self.curve = curve
        self.range = range
    }

    func parameter(_ value: Double) -> Double {
        range.lowerBound.addingProduct(value, range.upperBound - range.lowerBound)
    }

    func split() -> (Self, Self) {
        let (before, after) = curve.split(at: 0.5)
        let middle = parameter(0.5)
        return (.init(before, range: range.lowerBound...middle), .init(after, range: middle...range.upperBound))
    }
}

private struct TrimSplineGraph {
    private let curve: TrimSpline
    private let derivatives: [Point2]
    private let reversed: Bool

    init?(_ curve: TrimSpline, origin: Point2, axis: Point2) {
        let normal = Point2(-axis.y, axis.x)
        let projected = curve.poles.map { Point2(simd_dot($0 - origin, axis), simd_dot($0 - origin, normal)) }
        let reverse = projected[0].x > projected[3].x
        let poles = reverse ? Array(projected.reversed()) : projected
        let derivatives = zip(poles, poles.dropFirst()).map { 3 * ($0.1 - $0.0) }
        guard poles[3].x > poles[0].x, derivatives.allSatisfy({ $0.x >= 0 }) else { return nil }
        self.curve = .init(poles[0], poles[1], poles[2], poles[3])
        self.derivatives = derivatives
        self.reversed = reverse
    }

    var start: Double { curve.a.x }
    var end: Double { curve.d.x }

    func original(_ parameter: Double) -> Double { reversed ? 1 - parameter : parameter }

    func point(at parameter: Double) -> Point2 { curve.point(at: parameter) }

    private func derivative(at t: Double) -> Point2 {
        let left = derivatives[0] + t * (derivatives[1] - derivatives[0])
        let right = derivatives[1] + t * (derivatives[2] - derivatives[1])
        return left + t * (right - left)
    }

    func slope(at parameter: Double) -> Double {
        let tangent = derivative(at: parameter)
        return tangent.y / tangent.x
    }

    func parameter(at x: Double) -> Double {
        if x <= start { return 0 }
        if x >= end { return 1 }
        var lower = 0.0, upper = 1.0, t = (x - start) / (end - start)
        let roundoff = 2 * max(abs(x).ulp, (end - start).ulp)
        for iteration in 0..<56 {
            let error = point(at: t).x - x
            if abs(error) <= roundoff { return t }
            if error < 0 { lower = t } else { upper = t }
            let next = t - error / derivative(at: t).x
            t = iteration < 12 && next > lower && next < upper ? next : (lower + upper) * 0.5
        }
        return t
    }

    func hasDistinctSlopes(from other: TrimSplineGraph) -> Bool {
        // Convex combinations of the derivative poles preserve the sign of
        // these determinants. Interior Bézier weights are positive, so zero
        // determinants at a stationary endpoint do not defeat monotonicity.
        var positive = true, negative = true
        var strictlyOrdered = false
        for a in derivatives {
            for b in other.derivatives {
                let determinant = Self.cross(a, b)
                positive = positive && determinant >= 0
                negative = negative && determinant <= 0
                strictlyOrdered = strictlyOrdered || determinant != 0
            }
        }
        return strictlyOrdered && (positive || negative)
    }

    var curvatureRange: ClosedRange<Double>? {
        let dx = derivatives.map(\.x)
        guard let minimum = dx.min(), let maximum = dx.max(), minimum > 0 else { return nil }
        let seconds = zip(derivatives, derivatives.dropFirst()).map { 2 * ($0.1 - $0.0) }
        let numerator = derivatives.flatMap { a in seconds.map { Self.cross(a, $0) } }
        let low = numerator.min()!, high = numerator.max()!
        let lower = low / pow(low < 0 ? minimum : maximum, 3)
        let upper = high / pow(high < 0 ? maximum : minimum, 3)
        guard lower.isFinite, upper.isFinite else { return nil }
        return lower.nextDown...upper.nextUp
    }

    func isHorizontal(within tolerance: Double) -> Bool {
        curve.poles.allSatisfy { abs($0.y - curve.a.y) <= tolerance }
    }

    private static func cross(_ a: Point2, _ b: Point2) -> Double {
        let left = a.x * b.y, right = a.y * b.x
        // Preserve a small determinant when nearly parallel products round to
        // the same value. Subtract the rounded products and their residuals.
        return (left - right) + ((-left).addingProduct(a.x, b.y) - (-right).addingProduct(a.y, b.x))
    }
}

private struct TrimGraphSample {
    let x: Double
    let first: Double
    let second: Double
    let gap: Double

    static func bisect(from first: Self, to last: Self, sample: (Double) -> Self, value: (Self) -> Double) -> Self {
        var lower = first, upper = last
        let sign = value(first).sign
        for _ in 0..<54 {
            let x = lower.x + (upper.x - lower.x) * 0.5
            if x == lower.x || x == upper.x { break }
            let test = sample(x)
            let y = value(test)
            if y == 0 { return test }
            if y.sign == sign { lower = test } else { upper = test }
        }
        return abs(value(lower)) <= abs(value(upper)) ? lower : upper
    }
}

private struct BernsteinPolynomial {
    let coefficients: [Double]

    init(_ coefficients: [Double]) { self.coefficients = coefficients }

    var derivative: BernsteinPolynomial {
        let degree = Double(coefficients.count - 1)
        return BernsteinPolynomial(zip(coefficients, coefficients.dropFirst()).map { degree * ($0.1 - $0.0) })
    }

    func value(at parameter: Double) -> Double {
        var work = coefficients
        for end in stride(from: work.count - 1, to: 0, by: -1) {
            for index in 0..<end {
                work[index] = (1 - parameter) * work[index] + parameter * work[index + 1]
            }
        }
        return work[0]
    }

    var roots: [Double] {
        guard coefficients.count > 1, let scale = coefficients.map(abs).max(), scale > 0,
              scale.isFinite else { return [] }
        let roundoff = 32 * scale * Double.ulpOfOne
        let stops = [0] + derivative.roots.filter { $0 > 0 && $0 < 1 } + [1]
        let samples = stops.map { ($0, value(at: $0)) }
        // The derivative's roots split the interval into monotonic spans.
        // A stationary zero is also a root, even without a sign change.
        var roots = samples.filter { abs($0.1) <= roundoff }.map(\.0)
        for ((start, left), (end, right)) in zip(samples, samples.dropFirst()) {
            guard abs(left) > roundoff, abs(right) > roundoff, left.sign != right.sign else { continue }
            var low = start, high = end
            for _ in 0..<52 {
                let middle = (low + high) * 0.5
                if value(at: middle).sign == left.sign { low = middle }
                else { high = middle }
            }
            roots.append((low + high) * 0.5)
        }
        return roots.sorted()
    }
}
