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

public extension SketchDraft {
    func previewTrim(_ entity: CADID, near cursor: Point2) throws -> SketchTrim {
        guard let source = entities.first(where: { $0.id == entity }), source.curve.isValid(in: coordinateSpace) else {
            throw SketchError.invalid("Select a sketch curve to trim.")
        }
        let curve = source.curve
        let support = curve.trimSupport
        let parameterTolerance = SketchSolver.linearTolerance / curve.trimLength
        let closed = curve.kind == .circle
        var intersections: [Double] = []
        for other in entities where other.id != entity && other.curve.isValid(in: coordinateSpace) {
            for point in support.intersections(with: other.curve.trimSupport) {
                if let parameter = curve.trimParameter(at: point), other.curve.trimParameter(at: point) != nil {
                    intersections.append(parameter)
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
                guard reference.entityId == entity else { return false }
                switch reference.role {
                case .start: return !fragments.contains(where: \.keepsStart)
                case .end: return !fragments.contains(where: \.keepsEnd)
                case .entity:
                    return fragments.count > 1 || [.length, .equalLength, .midpoint].contains(constraint.kind)
                case .center, .origin: return false
                }
            }
        }
        return SketchTrim(removed: curve.trimmed(from: start, to: end), releasedConstraints: released,
                          source: source, cursor: cursor, fragments: fragments)
    }

    /// Returns suggested endpoint coincidences. The solver can accept each compatible joint.
    @discardableResult
    mutating func applyTrim(_ trim: SketchTrim, releasingConstraints: Bool = false) throws -> [SketchConstraint] {
        guard let index = entities.firstIndex(where: { $0.id == trim.source.id }),
              try previewTrim(trim.source.id, near: trim.cursor) == trim else {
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
}

private extension Curve {
    var trimLength: Double {
        switch self {
        case .line(let a, let b): simd_distance(a, b)
        case .arc(_, let radius, _, let sweep): radius * abs(sweep)
        case .circle(_, let radius): 2 * .pi * radius
        }
    }

    var trimSupport: TrimSupport {
        switch self {
        case .line(let a, let b): .line(a, b - a)
        case .arc(let center, let radius, _, _), .circle(let center, let radius): .circle(center, radius)
        }
    }

    func trimParameter(at point: Point2) -> Double? {
        let tolerance = SketchSolver.linearTolerance
        if let start = self.point(.start), simd_distance(start, point) <= tolerance { return 0 }
        if let end = self.point(.end), simd_distance(end, point) <= tolerance { return 1 }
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
        }
    }
}

private enum TrimSupport {
    // Trim parameters subsequently bound both supporting curves.
    case line(Point2, Point2)
    case circle(Point2, Double)

    func intersections(with other: TrimSupport) -> [Point2] {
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
        }
    }
}
