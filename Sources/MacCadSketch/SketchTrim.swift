import Foundation
import simd

private func tangentJoinConstraints(_ refs: [SketchRef]) -> [SketchConstraint] {
    [SketchConstraint(.coincident, refs), SketchConstraint(.tangentAtJoin, refs)]
}

private func cross2DExact(_ a: Point2, _ b: Point2) -> Double {
    let left = a.x * b.y, right = a.y * b.x
    // Preserve a small determinant when nearly parallel products round to
    // the same value. Subtract the rounded products and their residuals.
    return (left - right) + ((-left).addingProduct(a.x, b.y) - (-right).addingProduct(a.y, b.x))
}

private extension SketchConstraint.Kind {
    var dependsOnSpan: Bool { [.length, .equalLength, .midpoint, .fixPoint, .pointOnCurve].contains(self) }
}

public struct SketchTrim: Equatable, Sendable {
    public let removed: Curve, releasedConstraints: [SketchConstraint]
    public var retainedPointOnCurveCount: Int { retainedIncidences.count }
    fileprivate let source: SketchEntity, cursor: Point2, fragments: [Fragment]
    fileprivate let retainedIncidences: [CADID: Int]

    fileprivate struct Fragment: Equatable, Sendable {
        let curve: Curve
        let keepsStart: Bool, keepsEnd: Bool
        let startBoundary: SketchRef?, endBoundary: SketchRef?
    }
}

public struct SketchTrimPlan: Sendable {
    fileprivate struct Stop: Sendable {
        let parameter: Double
        var boundaries: [SketchEntity]

        mutating func add(_ boundary: SketchEntity) {
            if !boundaries.contains(where: { $0.id == boundary.id }) { boundaries.append(boundary) }
        }
    }

    fileprivate let source: SketchEntity, stops: [Stop], parameterTolerance: Double
    fileprivate let coordinateSpace: SketchCoordinateSpace, constraints: [SketchConstraint]
    fileprivate let incidencePoints: [CADID: Point2], generated: Set<CADID>

    public func preview(near cursor: Point2) throws -> SketchTrim {
        let curve = source.curve, closed = curve.kind == .circle, picked = curve.closestTrimParameter(to: cursor)
        guard !stops.contains(where: {
            let d = abs($0.parameter - picked); return d <= parameterTolerance || (closed && 1 - d <= parameterTolerance)
        }) else { throw SketchError.invalid("Click the span away from the intersection.") }
        let preceding = stops.last { $0.parameter < picked }, following = stops.first { $0.parameter > picked }
        let start = preceding?.parameter ?? (closed ? stops[stops.count - 1].parameter - 1 : 0)
        let end = following?.parameter ?? (closed ? stops[0].parameter + 1 : 1)
        func fragment(from a: Double, to b: Double, startStop: Stop? = nil, endStop: Stop? = nil) -> SketchTrim.Fragment {
            let retained = curve.trimmed(from: a, to: b)
            func boundary(_ role: SketchRef.Role, at stop: Stop?) -> SketchRef? {
                guard let stop, let point = retained.point(role) else { return nil }
                return boundaryReference(at: point, on: stop.boundaries, excluding: generated)
            }
            return .init(curve: retained, keepsStart: startStop == nil, keepsEnd: endStop == nil,
                         startBoundary: boundary(.start, at: startStop), endBoundary: boundary(.end, at: endStop))
        }
        let fragments: [SketchTrim.Fragment] = if closed {
            [fragment(from: end, to: start + 1, startStop: following ?? stops.first, endStop: preceding ?? stops.last)]
        } else {
            (start > 0 ? [fragment(from: 0, to: start, endStop: preceding)] : [])
                + (end < 1 ? [fragment(from: end, to: 1, startStop: following)] : [])
        }
        guard fragments.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The trim would leave a span below the minimum sketch size.")
        }
        var retainedIncidences: [CADID: Int] = [:]
        let released = constraints.filter { constraint in
            if constraint.kind == .pointOnCurve, constraint.refs.last == source.ref(.entity) {
                guard let point = incidencePoints[constraint.id] else { return true }
                let matching = fragments.indices.filter { fragments[$0].curve.distance(to: point) <= SketchSolver.linearTolerance }
                guard matching.count == 1 else { return true }
                retainedIncidences[constraint.id] = matching[0]
                return false
            }
            return constraint.refs.contains { ref in
                guard ref.entityId == source.id else { return false }
                switch ref.role {
                case .start: return !fragments.contains(where: \.keepsStart)
                case .end: return !fragments.contains(where: \.keepsEnd)
                case .entity: return fragments.count > 1 || constraint.kind.dependsOnSpan
                case .point, .control1, .control2: return true
                case .center, .origin: return false
                }
            }
        }
        return SketchTrim(removed: curve.trimmed(from: start, to: end), releasedConstraints: released,
                          source: source, cursor: cursor, fragments: fragments, retainedIncidences: retainedIncidences)
    }
}

public struct SketchExtend: Equatable, Sendable {
    public let added: Curve, endpoint: SketchRef.Role, releasedConstraints: [SketchConstraint], boundaryEndpoint: SketchRef?
    public let boundaryCurve: SketchRef?
    public var sourceID: CADID { source.id }
    fileprivate let source: SketchEntity, boundaries: [SketchEntity], replacement: Curve
}

private func boundaryReference(at point: Point2, on boundaries: [SketchEntity], excluding generated: Set<CADID>) -> SketchRef? {
    let eligible = boundaries.filter { !generated.contains($0.id) }
    let endpoints = eligible.flatMap { candidate in
        [SketchRef.Role.start, .end].compactMap { role in
            candidate.curve.point(role).flatMap { SketchGeometry2D.near($0, point) ? candidate.ref(role) : nil }
        }
    }
    if endpoints.count == 1 { return endpoints[0] }
    guard endpoints.isEmpty, eligible.count == 1, let boundary = eligible.first,
          boundary.curve.isProfileEdge, boundary.curve.kind != .spline,
          boundary.curve.distance(to: point) <= SketchSolver.linearTolerance else { return nil }
    return boundary.ref(.entity)
}

private func boundaryJoint(from endpoint: SketchRef, to boundary: SketchRef) -> SketchConstraint {
    SketchConstraint(boundary.role == .entity ? .pointOnCurve : .coincident, [endpoint, boundary])
}

public struct SketchOutlineOffset: Equatable, Sendable {
    public let draft: SketchDraft
    public let sourceIDs: Set<CADID>, copiedIDs: Set<CADID>
}

public struct SketchClosingEdgeProposal: Equatable, Sendable {
    public let first: SketchRef, second: SketchRef
    public let start: Point2, end: Point2
}

public enum ThinWallPlacement: String, Codable, CaseIterable, Sendable {
    case centered, inside, outside, left, right

    fileprivate func closedOffsets(thickness: Double, anchor: CADID?) throws -> (inside: Double, outside: Double) {
        guard anchor == nil else { throw ThinWallProfileError.path("A closed wall does not use a direction anchor.") }
        switch self {
        case .centered: return (thickness / 2, thickness / 2)
        case .inside: return (thickness, 0)
        case .outside: return (0, thickness)
        case .left, .right: throw ThinWallProfileError.path("Choose Centered, Inside, or Outside for a closed wall.")
        }
    }
}

public enum ThinWallProfileError: LocalizedError, Equatable, Sendable {
    case path(String), thickness(String)
    public var errorDescription: String? { switch self { case .path(let message), .thickness(let message): message } }
}

/// A one-way analytic offset. Each source curve is paired with a persistent generated curve.
public struct SketchOutlineLink: Codable, Equatable, Identifiable, Sendable {
    public let id: CADID, seed: CADID
    public var distance: Double, outward: Bool
    public let sourceIDs: [CADID], outputIDs: [CADID]

    public init(id: CADID = CADID(), seed: CADID, distance: Double, outward: Bool,
                sourceIDs: [CADID], outputIDs: [CADID]) {
        self.id = id; self.seed = seed; self.distance = distance; self.outward = outward
        self.sourceIDs = sourceIDs; self.outputIDs = outputIDs
    }

    private static let allowedKeys: Set<String> = ["id", "seed", "distance", "outward", "sourceIDs", "outputIDs"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(Self.allowedKeys)
        self.init(id: try object.field("id"), seed: try object.field("seed"), distance: try object.field("distance"),
                  outward: try object.field("outward"), sourceIDs: try object.field("sourceIDs"),
                  outputIDs: try object.field("outputIDs"))
    }
}

public struct SketchCornerFillet: Equatable, Sendable {
    public let draft: SketchDraft
    public let arcID: CADID, radiusConstraintID: CADID
    public let releasedConstraints: [SketchConstraint], removed: [Curve]
}

public struct SketchCornerChamfer: Equatable, Sendable {
    public let draft: SketchDraft
    public let bevelID: CADID, firstSetbackConstraintID: CADID, secondSetbackConstraintID: CADID?
    public let releasedConstraints: [SketchConstraint], removed: [Curve]
}

// MARK: - Corner Fillet and Chamfer

public extension SketchDraft {
    /// Shortens two meeting lines and joins their retained spans with a tangent arc.
    func filletCorner(between first: CADID, and second: CADID, radius: Double) throws -> SketchCornerFillet {
        guard Curve.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Enter a fillet radius from 0.001 to 100,000 mm.")
        }
        let corner = try lineCorner(between: first, and: second, treatment: .fillet)
        let a = corner.first, b = corner.second, u = a.direction, v = b.direction
        let lines: Set<CADID> = [first, second], inset = radius / tan(corner.angle / 2)
        let (start, end, remainingA, remainingB) = try corner.trim(
            firstInset: inset, secondInset: inset, in: coordinateSpace,
            message: "Use a smaller radius to leave both line segments."
        )
        let towardCenter = (corner.cross > 0 ? 1.0 : -1.0) * SketchGeometry2D.perp(u)
        let arc = Curve.arc(center: start + radius * towardCenter, radius: radius,
                            startAngle: Curve.positiveAngle(atan2(-towardCenter.y, -towardCenter.x)),
                            sweep: atan2(-corner.cross, -simd_dot(u, v)))
        guard !SketchGeometry2D.near(start, end), simd_dot(start - a.near, u) > 0, simd_dot(end - b.near, v) > 0 else {
            throw SketchError.invalid("The radius leaves a fillet too short to join. Use a larger radius.")
        }
        guard arc.isValid(in: coordinateSpace), arc.offsetFits(in: coordinateSpace),
              let arcEnd = arc.point(.end), SketchGeometry2D.near(arcEnd, end) else {
            throw SketchError.invalid("The fillet cannot be placed within the sketch bounds and join tolerance.")
        }
        try OffsetOutline.requireClear([arc], from: corner.neighbors,
                                       message: "The fillet would touch or cross another profile curve.")

        let replacedEndpoints: Set<SketchRef> = [a.endpoint, b.endpoint]
        let removedConstraints = constraints.filter { constraint in
            constraint.refs.contains(where: replacedEndpoints.contains)
                || constraint.kind.dependsOnSpan && constraint.refs.contains { $0.role == .entity && $0.entityId.map(lines.contains) == true }
        }
        let released = removedConstraints.filter { $0.kind != .coincident || Set($0.refs) != replacedEndpoints }
        let removedIDs = Set(removedConstraints.map(\.id))
        let arcEntity = SketchEntity(arc), radiusConstraint = SketchConstraint(.radius, [arcEntity.ref(.entity)], .scalar(radius))
        var result = self
        result.entities[corner.firstIndex].curve = remainingA; result.entities[corner.secondIndex].curve = remainingB
        result.entities.append(arcEntity)
        result.constraints.removeAll { removedIDs.contains($0.id) }
        result.constraints += tangentJoinConstraints([a.endpoint, arcEntity.ref(.start)])
            + tangentJoinConstraints([b.endpoint, arcEntity.ref(.end)]) + [radiusConstraint]
        return SketchCornerFillet(draft: result, arcID: arcEntity.id, radiusConstraintID: radiusConstraint.id,
                                  releasedConstraints: released, removed: [.line(a.near, start), .line(b.near, end)])
    }

    /// Replaces a sharp corner with a line and constrains the setbacks to the virtual original corner.
    func chamferCorner(between first: CADID, and second: CADID, firstSetback: Double,
                       secondSetback: Double? = nil) throws -> SketchCornerChamfer {
        let setbackB = secondSetback ?? firstSetback, range = SketchConstraint.linearDimensionRange
        guard range.contains(firstSetback), range.contains(setbackB) else {
            throw SketchError.invalid("Enter setbacks from 0.001 to 200,000 mm.")
        }
        let corner = try lineCorner(between: first, and: second, treatment: .chamfer)
        let a = corner.first, b = corner.second
        let (start, end, remainingA, remainingB) = try corner.trim(
            firstInset: firstSetback, secondInset: setbackB, in: coordinateSpace,
            message: "Use smaller setbacks to leave both line segments."
        )
        let bevel = SketchEntity(.line(start, end))
        let guideA = SketchEntity(.line(corner.point, start), construction: true)
        let guideB = SketchEntity(.line(corner.point, end), construction: true)
        guard [bevel, guideA, guideB].allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The chamfer is too short or falls outside the sketch bounds.")
        }
        try OffsetOutline.requireClear([bevel.curve], from: corner.neighbors,
                                       message: "The chamfer would touch or cross another profile curve.")

        let virtualCorner = guideA.ref(.start)
        let (retained, released) = chamferConstraints(on: [a, b], virtualCorner: virtualCorner)
        let guides = [guideA.ref(.entity), guideB.ref(.entity)]
        let lengthA = SketchConstraint(.length, [guides[0]], .scalar(firstSetback))
        let lengthB = secondSetback.map { SketchConstraint(.length, [guides[1]], .scalar($0)) }
        var result = self
        result.entities[corner.firstIndex].curve = remainingA; result.entities[corner.secondIndex].curve = remainingB
        result.entities += [bevel, guideA, guideB]
        result.constraints = retained + [SketchConstraint(.coincident, [virtualCorner, guideB.ref(.start)])]
            + tangentJoinConstraints([a.endpoint, guideA.ref(.end)])
            + tangentJoinConstraints([b.endpoint, guideB.ref(.end)]) + [
                SketchConstraint(.coincident, [a.endpoint, bevel.ref(.start)]),
                SketchConstraint(.coincident, [b.endpoint, bevel.ref(.end)]),
                lengthA, lengthB ?? SketchConstraint(.equalLength, guides)
            ]
        return SketchCornerChamfer(draft: result, bevelID: bevel.id, firstSetbackConstraintID: lengthA.id,
                                   secondSetbackConstraintID: lengthB?.id, releasedConstraints: released,
                                   removed: [.line(a.near, start), .line(b.near, end)])
    }
}

private enum SketchCornerTreatment {
    case fillet, chamfer
    var action: String { self == .fillet ? "filleting" : "chamfering" }
    var name: String { self == .fillet ? "fillet" : "chamfer" }
}

private struct SketchLineCorner {
    let firstIndex: Int, secondIndex: Int, first: SketchCornerArm, second: SketchCornerArm
    let point: Point2, angle: Double, cross: Double, neighbors: [Curve]

    func trim(firstInset: Double, secondInset: Double, in space: SketchCoordinateSpace,
              message: String) throws -> (start: Point2, end: Point2, remainingA: Curve, remainingB: Curve) {
        let start = point + firstInset * first.direction, end = point + secondInset * second.direction
        let remainingA = first.replacingEndpoint(with: start), remainingB = second.replacingEndpoint(with: end)
        guard simd_dot(first.far - start, first.direction) > 0, simd_dot(second.far - end, second.direction) > 0,
              remainingA.isValid(in: space), remainingB.isValid(in: space) else { throw SketchError.invalid(message) }
        return (start, end, remainingA, remainingB)
    }
}

private struct SketchCornerArm {
    let endpoint: SketchRef, near: Point2, far: Point2
    var direction: Point2 { simd_normalize(far - near) }
    var farEndpoint: SketchRef? { endpoint.entityId?.ref(endpoint.role.oppositeEndpoint) }

    static func ends(of entity: SketchEntity, in space: SketchCoordinateSpace) -> [Self]? {
        guard case .line(let start, let end) = entity.curve, entity.curve.isValid(in: space) else { return nil }
        return [.init(endpoint: entity.ref(.start), near: start, far: end),
                .init(endpoint: entity.ref(.end), near: end, far: start)]
    }

    func replacingEndpoint(with point: Point2) -> Curve { endpoint.role == .start ? .line(point, far) : .line(far, point) }
}

private extension SketchDraft {
    func requireUnlinkedForEdit(_ ids: Set<CADID>, action: String, includingOutlines: Bool = false) throws {
        guard ids.isDisjoint(with: linkedPatternEntities), sketchPatterns.allSatisfy({ ids.isDisjoint(with: $0.sourceIDs) }) else {
            throw SketchError.invalid("Make the sketch pattern independent before \(action) its source or copied curves.")
        }
        guard ids.isDisjoint(with: linkedMirrorEntities),
              mirrorLinks.allSatisfy({ !ids.contains($0.axisID) && ids.isDisjoint(with: $0.sourceIDs) }) else {
            throw SketchError.invalid("Make the linked mirror independent before \(action) its source, axis, or copied curves.")
        }
        if includingOutlines {
            guard ids.isDisjoint(with: linkedOutlineEntities), outlineOffsets.allSatisfy({ ids.isDisjoint(with: $0.sourceIDs) }) else {
                throw SketchError.invalid("Make the linked outline independent before \(action) its source or copied curves.")
            }
        }
    }

    func lineCorner(between first: CADID, and second: CADID, treatment: SketchCornerTreatment) throws -> SketchLineCorner {
        guard first != second,
              let firstIndex = entities.firstIndex(where: { $0.id == first && !$0.construction }),
              let secondIndex = entities.firstIndex(where: { $0.id == second && !$0.construction }),
              let firstArms = SketchCornerArm.ends(of: entities[firstIndex], in: coordinateSpace),
              let secondArms = SketchCornerArm.ends(of: entities[secondIndex], in: coordinateSpace) else {
            throw SketchError.invalid("Select two profile lines that share a corner.")
        }
        let lines: Set<CADID> = [first, second]
        try requireUnlinkedForEdit(lines, action: treatment.action, includingOutlines: treatment == .chamfer)
        guard !constraints.contains(where: {
            $0.kind == .lockCurve && $0.refs.contains { $0.entityId.map(lines.contains) == true }
        }) else {
            throw SketchError.invalid("Make the selected lines independent before \(treatment == .fillet ? "rounding" : "chamfering") their corner.")
        }
        let joints = firstArms.flatMap { a in secondArms.filter { SketchGeometry2D.near(a.near, $0.near) }.map { (a, $0) } }
        guard joints.count == 1, let (a, b) = joints.first else {
            throw SketchError.invalid("The two lines must share exactly one endpoint.")
        }
        let u = a.direction, v = b.direction, cross = SketchGeometry2D.cross(u, v)
        let angle = atan2(abs(cross), simd_dot(u, v)), angularTolerance = SketchSolver.angularTolerance
        guard angle > angularTolerance, angle < .pi - angularTolerance else {
            throw SketchError.invalid("A \(treatment.name) needs a corner between non-collinear lines.")
        }
        let point = a.near + (SketchGeometry2D.cross(b.near - a.near, v) / cross) * u
        guard SketchGeometry2D.near(point, a.near), SketchGeometry2D.near(point, b.near) else {
            throw SketchError.invalid("The supports do not meet close enough to the shared endpoint.")
        }
        let neighbors = entities.compactMap { !$0.construction && !lines.contains($0.id) && $0.curve.isValid(in: coordinateSpace) ? $0.curve : nil }
        guard !neighbors.contains(where: { curve in
            [point, a.near, b.near].contains { curve.outlineDistance(to: $0) <= SketchSolver.linearTolerance }
        }) else { throw SketchError.invalid("The corner also meets another profile curve.") }
        return SketchLineCorner(firstIndex: firstIndex, secondIndex: secondIndex, first: a, second: b,
                                point: point, angle: angle, cross: cross, neighbors: neighbors)
    }

    func chamferConstraints(on arms: [SketchCornerArm], virtualCorner: SketchRef)
        -> (retained: [SketchConstraint], released: [SketchConstraint]) {
        let replaced = Set(arms.map(\.endpoint)), armIDs = Set(arms.compactMap(\.endpoint.entityId))
        var retained: [SketchConstraint] = [], released: [SketchConstraint] = []
        for constraint in constraints {
            let references = Set(constraint.refs)
            if constraint.kind == .coincident && references == replaced { continue }
            let usesOriginalEndpoint = !references.isDisjoint(with: replaced)
            let usesOriginalArm = constraint.refs.contains { $0.role == .entity && $0.entityId.map(armIDs.contains) == true }
            if (usesOriginalArm && constraint.kind != .length && constraint.kind.dependsOnSpan)
                || (usesOriginalEndpoint && constraint.kind == .tangentAtJoin) { released.append(constraint); continue }
            var mapped = constraint
            if constraint.kind == .length, usesOriginalArm, let entityID = constraint.refs.first?.entityId,
               let far = arms.first(where: { $0.endpoint.entityId == entityID })?.farEndpoint {
                mapped.kind = .distance; mapped.refs = [virtualCorner, far]
            } else if usesOriginalEndpoint {
                mapped.refs = constraint.refs.map { replaced.contains($0) ? virtualCorner : $0 }
            }
            if mapped != constraint {
                let changed = Set(mapped.refs)
                if changed.count != mapped.refs.count || retained.contains(where: { $0.kind == mapped.kind && Set($0.refs) == changed }) {
                    released.append(constraint); continue
                }
            }
            retained.append(mapped)
        }
        return (retained, released)
    }
}

// MARK: - Thin Wall, Closing Edge, and Outline Offset

public extension SketchDraft {
    static let thinWallThicknessRange = 0.002...100_000.0

    /// Proposes a straight closure for one otherwise simple open line and arc path.
    func closingEdgeProposal() -> SketchClosingEdgeProposal? {
        guard let path = try? ConnectedSketchPath(entities: entities.filter(\.contributesToProfile),
                                                  space: coordinateSpace, purpose: .closingEdge) else { return nil }
        return try? path.closingEdge(in: coordinateSpace)
    }

    func addingClosingEdge(_ proposal: SketchClosingEdgeProposal) throws -> SketchDraft {
        try Task.checkCancellation()
        guard closingEdgeProposal() == proposal else {
            throw SketchError.invalid("The sketch changed. Preview its current closing edge.")
        }
        let edge = SketchEntity(.line(proposal.end, proposal.start))
        var draft = self
        draft.entities.append(edge)
        draft.constraints += [
            SketchConstraint(.coincident, [edge.ref(.start), proposal.second]),
            SketchConstraint(.coincident, [edge.ref(.end), proposal.first])
        ]
        return draft
    }

    private func thinWallCircle(in source: [SketchEntity]) throws -> (id: CADID, center: Point2, radius: Double)? {
        guard source.count == 1, let circle = source.first, case .circle(let center, let radius) = circle.curve else { return nil }
        guard circle.curve.isValid(in: coordinateSpace), circle.curve.offsetFits(in: coordinateSpace) else {
            throw ThinWallProfileError.path("The circle must fit inside the sketch bounds.")
        }
        return (circle.id, center, radius)
    }

    /// Save the suggested curve ID with Left or Right to preserve the authored direction across edits.
    func thinWallPath() throws -> (closed: Bool, anchor: CADID?) {
        let source = entities.filter(\.contributesToProfile)
        if try thinWallCircle(in: source) != nil { return (true, nil) }
        return try ConnectedSketchPath(entities: source, space: coordinateSpace).wallPath
    }

    /// Builds a closed section using the total wall thickness on the solved sketch path.
    func thinWallProfile(thickness: Double, placement: ThinWallPlacement = .centered, anchor: CADID? = nil) throws -> SketchDraft {
        guard Self.thinWallThicknessRange.contains(thickness) else {
            throw ThinWallProfileError.thickness("Enter a wall thickness from 0.002 to 100,000 mm.")
        }
        let source = entities.filter(\.contributesToProfile), section: [SketchEntity]
        if let circle = try thinWallCircle(in: source) {
            let offsets = try placement.closedOffsets(thickness: thickness, anchor: anchor)
            let outer = Curve.circle(center: circle.center, radius: circle.radius + offsets.outside)
            let inner = Curve.circle(center: circle.center, radius: circle.radius - offsets.inside)
            guard inner.isValid(in: coordinateSpace) else {
                throw ThinWallProfileError.thickness("The wall closes the inside of the circle. Use a smaller thickness.")
            }
            guard outer.isValid(in: coordinateSpace), outer.offsetFits(in: coordinateSpace) else {
                throw ThinWallProfileError.thickness("The wall would exceed the supported sketch size. Use a smaller thickness.")
            }
            section = [ConnectedSketchPath.entity(outer, source: circle.id, role: "outer"),
                       ConnectedSketchPath.entity(inner, source: circle.id, role: "inner")]
        } else {
            section = try ConnectedSketchPath(entities: source, space: coordinateSpace)
                .section(thickness: thickness, placement: placement, anchor: anchor, space: coordinateSpace)
        }
        return SketchDraft(entities: section, coordinateSpace: coordinateSpace)
    }

    /// Copies one closed outline, using metric distance from its geometric interior or exterior.
    func offsetOutline(from seed: CADID, distance: Double, outward: Bool) throws -> SketchOutlineOffset {
        let offset = try analyticOutlineOffset(from: seed, distance: distance, outward: outward)
        var result = self
        if case .circle(let center, let radius)? = offset.curves.first, offset.curves.count == 1 {
            let copiedID = try result.positionedCircle(center: center, radius: radius)
            return SketchOutlineOffset(draft: result, sourceIDs: [seed], copiedIDs: [copiedID])
        }
        let additions = offset.curves.map { SketchEntity($0) }, ids = additions.map(\.id)
        result.entities += additions; result.constraints += Self.closedLoopCoincidences(ids)
        return SketchOutlineOffset(draft: result, sourceIDs: Set(offset.sourceIDs), copiedIDs: Set(ids))
    }

    /// Creates a linked copy without adding independent degrees of freedom.
    func linkedOffsetOutline(from seed: CADID, distance: Double, outward: Bool) throws -> SketchOutlineOffset {
        try validateOutlineOffsets()
        let offset = try analyticOutlineOffset(from: seed, distance: distance, outward: outward)
        guard linkedCopyEntities.isDisjoint(with: offset.sourceIDs) else {
            throw SketchError.invalid("Make linked copies independent before linking an outline to them.")
        }
        let additions = offset.curves.map { SketchEntity($0) }, ids = additions.map(\.id)
        let link = SketchOutlineLink(seed: seed, distance: distance, outward: outward, sourceIDs: offset.sourceIDs, outputIDs: ids)
        var result = self
        result.entities += additions; result.outlineOffsets.append(link)
        return SketchOutlineOffset(draft: result, sourceIDs: Set(link.sourceIDs), copiedIDs: Set(link.outputIDs))
    }

    /// Changes the linked distance or direction while retaining its generated curve identities.
    func editingOutlineOffset(_ id: CADID, distance: Double, outward: Bool) throws -> SketchOutlineOffset {
        guard let index = outlineOffsets.firstIndex(where: { $0.id == id }) else {
            throw SketchError.invalid("The linked offset is no longer available.")
        }
        var proposed = self
        proposed.outlineOffsets[index].distance = distance; proposed.outlineOffsets[index].outward = outward
        try proposed.validateOutlineOffsets()
        let link = proposed.outlineOffsets[index], outline = proposed.linkedSketchCopySourceDraft
        let replayed = try outline.replayingOutlineOffsets(on: outline.outlineSourceDraft)
        let draft = proposed.hasLinkedSketchCopies ? try proposed.replayingLinkedSketchCopies(on: replayed) : replayed
        return SketchOutlineOffset(draft: draft, sourceIDs: Set(link.sourceIDs), copiedIDs: Set(link.outputIDs))
    }

    /// Keeps the generated curves in place and releases them for direct editing.
    mutating func makeOutlineOffsetIndependent(_ id: CADID) {
        guard let index = outlineOffsets.firstIndex(where: { $0.id == id }) else { return }
        constraints += Self.closedLoopCoincidences(outlineOffsets.remove(at: index).outputIDs)
    }

    /// Validates the dependency order and references without relying on cached generated coordinates.
    func validateOutlineOffsets() throws {
        guard !outlineOffsets.isEmpty else { return }
        let invalid = SketchError.invalid("Invalid linked outline references or dependency order.")
        let byID = Dictionary(entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), generated = linkedOutlineEntities
        guard byID.count == entities.count, Set(outlineOffsets.map(\.id)).count == outlineOffsets.count,
              generated.count == outlineOffsets.reduce(0, { $0 + $1.outputIDs.count }) else { throw invalid }
        guard !constraints.contains(where: { $0.refs.contains { $0.entityId.map(generated.contains) == true } }) else {
            throw SketchError.invalid("Make the linked offset independent before constraining its curves.")
        }
        var available = Set(byID.keys).subtracting(generated)
        for link in outlineOffsets {
            try Self.validateOutlineDistance(link.distance)
            guard link.sourceIDs.first == link.seed, link.sourceIDs.count == link.outputIDs.count,
                  Set(link.sourceIDs).count == link.sourceIDs.count else { throw invalid }
            guard link.sourceIDs.allSatisfy(available.contains) else {
                throw SketchError.invalid("The source boundary of a linked offset is unavailable. Make the offset independent before removing its source curves.")
            }
            for (sourceID, outputID) in zip(link.sourceIDs, link.outputIDs) {
                guard let source = byID[sourceID], let output = byID[outputID],
                      source.contributesToProfile, output.contributesToProfile, source.curve.kind == output.curve.kind,
                      source.curve.kind != .spline, (source.curve.kind == .circle) == (link.sourceIDs.count == 1) else { throw invalid }
            }
            available.formUnion(link.outputIDs)
        }
    }
}

extension SketchDraft {
    var linkedOutlineEntities: Set<CADID> { Set(outlineOffsets.flatMap(\.outputIDs)) }

    var outlineSourceDraft: SketchDraft {
        let generated = linkedOutlineEntities
        return SketchDraft(entities: entities.filter { !generated.contains($0.id) }, constraints: constraints, coordinateSpace: coordinateSpace)
    }

    func replayingOutlineOffsets(on solved: SketchDraft) throws -> SketchDraft {
        var result = solved
        for link in outlineOffsets {
            try Task.checkCancellation()
            let offset = try result.analyticOutlineOffset(from: link.seed, distance: link.distance, outward: link.outward)
            guard offset.sourceIDs == link.sourceIDs else {
                throw SketchError.invalid("The source boundary of a linked offset has changed. Make the offset independent before changing its curves.")
            }
            result.entities += zip(offset.curves, link.outputIDs).map { SketchEntity($0, id: $1) }
        }
        let byID = Dictionary(uniqueKeysWithValues: result.entities.map { ($0.id, $0) })
        result.entities = try entities.map { entity in
            guard let replayed = byID[entity.id] else { throw SketchError.invalid("A linked offset curve is missing.") }
            return replayed
        }
        result.outlineOffsets = outlineOffsets
        return result
    }

    private static func validateOutlineDistance(_ distance: Double) throws {
        guard SketchConstraint.linearDimensionRange.contains(distance) else {
            throw SketchError.invalid("Enter an offset distance from 0.001 to 200,000 mm.")
        }
    }

    private func analyticOutlineOffset(from seed: CADID, distance: Double, outward: Bool) throws -> (sourceIDs: [CADID], curves: [Curve]) {
        try Self.validateOutlineDistance(distance)
        let boundaries = entities.filter(\.contributesToProfile)
        guard let source = boundaries.first(where: { $0.id == seed }), source.curve.isValid(in: coordinateSpace) else {
            throw SketchError.invalid("Select a circle, line, or arc from the outline to offset.")
        }
        if case .circle(let center, let radius) = source.curve {
            let copy = Curve.circle(center: center, radius: radius + (outward ? distance : -distance))
            guard copy.isValid(in: coordinateSpace), copy.offsetFits(in: coordinateSpace) else {
                throw SketchError.invalid("The circle offset would collapse its radius or exceed the sketch bounds.")
            }
            let others = boundaries.filter { $0.id != seed }.map(\.curve)
            try OffsetOutline.requireClear([source.curve], from: others, message: "The selected circle touches or crosses another curve.")
            try OffsetOutline.requireClear([copy], from: others, message: "The offset outline would touch or cross another curve.")
            return ([seed], [copy])
        }
        let outline = try OffsetOutline(seed: source, boundaries: boundaries, space: coordinateSpace)
        let original = outline.curves, neighbors = boundaries.filter { !outline.ids.contains($0.id) }.map(\.curve)
        try OffsetOutline.requireSimple(original, message: "The selected outline touches or crosses itself.")
        try OffsetOutline.requireClear(original, from: neighbors, message: "The selected outline touches or crosses another curve.")
        let copy = try outline.offset(distance: distance, outward: outward, space: coordinateSpace)
        try OffsetOutline.requireSimple(copy, message: "The offset outline would touch or cross itself.")
        try OffsetOutline.requireClear(copy, from: boundaries.map(\.curve), message: "The offset outline would touch or cross existing geometry.")
        let (inner, outer) = outward ? (original, copy) : (copy, original)
        guard let point = inner.first?.point(.start), OffsetOutline.contains(point, inside: outer) else {
            throw SketchError.invalid("The offset collapses the outline. Use a smaller distance.")
        }
        return (outline.orderedIDs, copy)
    }
}

private struct OffsetOutline {
    let curves: [Curve], ids: Set<CADID>, orderedIDs: [CADID]
    private static let tolerance = SketchSolver.linearTolerance

    init(seed: SketchEntity, boundaries: [SketchEntity], space: SketchCoordinateSpace) throws {
        func supported(_ curve: Curve) -> Bool { (curve.kind == .line || curve.kind == .arc) && curve.isValid(in: space) }
        let open = SketchError.invalid("Select a single closed outline with unbranched endpoints.")
        let unsupported = SketchError.invalid("An offset outline can contain only whole lines and circular arcs.")
        guard supported(seed.curve) else { throw unsupported }
        var curves = [seed.curve], orderedIDs = [seed.id], used: Set<CADID> = [seed.id], current = seed.id
        while let end = curves.last?.point(.end) {
            let joints = boundaries.filter { $0.id != current }.flatMap { entity in
                [SketchRef.Role.start, .end].compactMap { role in
                    entity.curve.point(role).flatMap { SketchGeometry2D.near($0, end) ? (entity, role) : nil }
                }
            }
            guard joints.count == 1, let (next, entry) = joints.first else { throw open }
            if next.id == seed.id { guard entry == .start, curves.count > 1 else { throw open }; break }
            guard supported(next.curve) else { throw unsupported }
            guard used.insert(next.id).inserted else { throw open }
            current = next.id; orderedIDs.append(next.id)
            curves.append(entry == .start ? next.curve : next.curve.trimmed(from: 1, to: 0))
        }
        self.curves = curves; ids = used; self.orderedIDs = orderedIDs
    }

    func offset(distance: Double, outward: Bool, space: SketchCoordinateSpace) throws -> [Curve] {
        let area = Self.signedArea(curves), collapsed = ShiftFailure.collapsed.outlineError
        guard area.isFinite, abs(area) > Self.tolerance * Self.tolerance else { throw collapsed }
        let copy: [Curve]
        do { copy = try Self.shifted(curves, left: ((area > 0) != outward ? 1 : -1) * distance, closed: true, space: space) }
        catch let failure as ShiftFailure { throw failure.outlineError }
        let copiedArea = Self.signedArea(copy)
        guard copiedArea.isFinite, (copiedArea > 0) == (area > 0),
              outward ? abs(copiedArea) > abs(area) : abs(copiedArea) < abs(area) else { throw collapsed }
        return copy
    }

    enum ShiftFailure: Error {
        case collapsed, unsupported, corner, tangent, gap, bounds

        var outlineError: SketchError {
            switch self {
            case .collapsed: .invalid("The offset collapses an edge or radius. Use a smaller distance.")
            case .unsupported: .invalid("The selected outline contains an unsupported curve.")
            case .corner: .invalid("An offset corner could not be resolved.")
            case .tangent, .gap: .invalid("Curves meeting an arc must be tangent to offset the outline.")
            case .bounds: .invalid("The offset would exceed the sketch bounds or make an edge too short.")
            }
        }

        var thinWallError: ThinWallProfileError {
            switch self {
            case .collapsed: .thickness("The wall collapses an edge or arc. Use a smaller thickness.")
            case .unsupported: .path("Use whole lines and circular arcs, or one standalone circle.")
            case .corner: .path("The path reverses at a corner. Remove the overlap or change the corner angle.")
            case .tangent: .path("A line or arc meeting an arc must be tangent. Add a tangent constraint at the joint.")
            case .gap: .thickness("An offset arc joint opens at this thickness. Use a smaller thickness or refine its tangency.")
            case .bounds: .thickness("The wall exceeds the sketch bounds or makes an edge too short. Use a smaller thickness.")
            }
        }
    }

    static func shifted(_ curves: [Curve], left: Double, closed: Bool, space: SketchCoordinateSpace) throws -> [Curve] {
        let shifted = try curves.map { curve -> Curve in
            switch curve {
            case .line(let start, let end):
                let displacement = left * SketchGeometry2D.perp(simd_normalize(end - start))
                return .line(start + displacement, end + displacement)
            case .arc(let center, let radius, let start, let sweep):
                let newRadius = radius - (sweep > 0 ? left : -left)
                guard Curve.supportedRadiusRange.contains(newRadius),
                      newRadius * abs(sweep) >= SketchConstraint.linearDimensionRange.lowerBound else { throw ShiftFailure.collapsed }
                return .arc(center: center, radius: newRadius, startAngle: start, sweep: sweep)
            case .point, .circle, .spline: throw ShiftFailure.unsupported
            }
        }
        let corners = try curves.indices.map { index -> Point2 in
            if !closed, index == 0 {
                guard let point = shifted[index].point(.start) else { throw ShiftFailure.unsupported }
                return point
            }
            let previous = (index + curves.count - 1) % curves.count
            return try Self.join(curves[previous], curves[index], shifted[previous], shifted[index])
        }
        let copy = try shifted.enumerated().map { index, curve -> Curve in
            guard case .line(let first, let last) = curve else { return curve }
            let start = corners[index], end = !closed && index == corners.count - 1 ? last : corners[(index + 1) % corners.count]
            guard simd_dot(end - start, last - first) > 0 else { throw ShiftFailure.collapsed }
            return .line(start, end)
        }
        guard copy.allSatisfy({ $0.isValid(in: space) && $0.offsetFits(in: space) }) else { throw ShiftFailure.bounds }
        return copy
    }

    private static func join(_ first: Curve, _ second: Curve, _ shiftedFirst: Curve, _ shiftedSecond: Curve) throws -> Point2 {
        guard let end = shiftedFirst.point(.end), let start = shiftedSecond.point(.start),
              let u = first.outlineTangent(at: .end), let v = second.outlineTangent(at: .start) else { throw ShiftFailure.corner }
        if first.kind == .arc || second.kind == .arc {
            guard simd_dot(u, v) > 0, abs(SketchGeometry2D.cross(u, v)) <= SketchSolver.angularTolerance else { throw ShiftFailure.tangent }
            guard SketchGeometry2D.near(end, start) else { throw ShiftFailure.gap }
            return first.kind == .arc ? end : start
        }
        let determinant = SketchGeometry2D.cross(u, v)
        if abs(determinant) > 1e-12 { return end + u * (SketchGeometry2D.cross(start - end, v) / determinant) }
        guard simd_dot(u, v) > 0, SketchGeometry2D.near(end, start) else { throw ShiftFailure.corner }
        return (end + start) * 0.5
    }

    static func signedArea(_ curves: [Curve]) -> Double {
        guard let origin = curves.first?.point(.start) else { return 0 }
        return curves.reduce(0.0) { area, curve in
            guard let start = curve.point(.start), let end = curve.point(.end) else { return area }
            if case .arc(let center, let radius, _, let sweep) = curve {
                return area + SketchGeometry2D.cross(center - origin, end - start) + radius * radius * sweep
            }
            return area + SketchGeometry2D.cross(start - origin, end - origin)
        } * 0.5
    }

    static func requireSimple(_ curves: [Curve], closed: Bool = true, message: String) throws {
        let margin = 2 * tolerance, bounds = curves.map(\.boundingBox)
        for first in curves.indices {
            let next = (first + 1) % curves.count, boxA = bounds[first]
            for second in (first + 1)..<curves.count {
                guard boxA.overlaps(bounds[second], margin: margin) else { continue }
                var joints: [Point2] = []
                if second == next, let point = curves[first].point(.end) { joints.append(point) }
                if closed, first == 0, second == curves.count - 1, let point = curves[first].point(.start) { joints.append(point) }
                if try contacts(curves[first], curves[second], excluding: joints) { throw SketchError.invalid(message) }
            }
        }
    }

    static func requireClear(_ curves: [Curve], from others: [Curve], message: String) throws {
        let validOthers = others.filter { $0.isValid(in: .planarFace) }
        guard !validOthers.isEmpty else { return }
        let margin = 2 * tolerance, curveBounds = curves.map(\.boundingBox), otherBounds = validOthers.map(\.boundingBox)
        for (i, curve) in curves.enumerated() {
            let boxA = curveBounds[i]
            for (j, other) in validOthers.enumerated() where boxA.overlaps(otherBounds[j], margin: margin) {
                if (try? contacts(curve, other, excluding: [])) != false { throw SketchError.invalid(message) }
            }
        }
    }

    private static func contacts(_ first: Curve, _ second: Curve, excluding joints: [Point2]) throws -> Bool {
        guard let firstSupport = first.trimSupport, let secondSupport = second.trimSupport,
              first.boundingBox.overlaps(second.boundingBox, margin: 2 * tolerance) else { return false }
        func excluded(_ point: Point2) -> Bool { joints.contains { SketchGeometry2D.near($0, point) } }
        if overlaps(first, second) { return true }
        for (curve, other) in [(first, second), (second, first)] {
            for end in [SketchRef.Role.start, .end] where curve.point(end).map({ !excluded($0) && other.outlineDistance(to: $0) <= tolerance }) == true {
                return true
            }
        }
        for point in try firstSupport.intersections(with: secondSupport)
            where !excluded(point) && first.trimParameter(at: point) != nil && second.trimParameter(at: point) != nil {
            return true
        }
        return stationaryContacts(first, second).contains { a, b in
            SketchGeometry2D.near(a, b) && (!excluded(a) || !excluded(b))
                && first.trimParameter(at: a) != nil && second.trimParameter(at: b) != nil
        }
    }

    private static func overlaps(_ first: Curve, _ second: Curve) -> Bool {
        if case .line(let a, let b) = first, case .line(let c, let d) = second {
            let direction = simd_normalize(b - a)
            guard abs(SketchGeometry2D.cross(direction, c - a)) <= tolerance,
                  abs(SketchGeometry2D.cross(direction, d - a)) <= tolerance else { return false }
            let first = simd_dot(c - a, direction), last = simd_dot(d - a, direction)
            return min(simd_distance(a, b), max(first, last)) - max(0, min(first, last)) > tolerance
        }
        if case .circle(let a, let r) = first.trimSupport, case .circle(let b, let s) = second.trimSupport,
           SketchGeometry2D.near(a, b), abs(r - s) <= tolerance {
            return first.outlineAngleSpans.contains { u in
                second.outlineAngleSpans.contains { v in (min(u.upperBound, v.upperBound) - max(u.lowerBound, v.lowerBound)) * min(r, s) > tolerance }
            }
        }
        return false
    }

    private static func stationaryContacts(_ first: Curve, _ second: Curve) -> [(Point2, Point2)] {
        func lineAndCircle(_ start: Point2, _ span: Point2, _ center: Point2, _ radius: Double) -> [(Point2, Point2)] {
            let n = SketchGeometry2D.perp(simd_normalize(span)), offset = simd_dot(center - start, n)
            return [(center - offset * n, center + (offset >= 0 ? -radius : radius) * n)]
        }
        switch (first.trimSupport, second.trimSupport) {
        case (.line(let a, let d), .circle(let b, let r)): return lineAndCircle(a, d, b, r)
        case (.circle(let b, let r), .line(let a, let d)): return lineAndCircle(a, d, b, r).map { ($0.1, $0.0) }
        case (.circle(let a, let r), .circle(let b, let s)):
            guard a != b else { return [] }
            let direction = simd_normalize(b - a)
            return [-r, r].flatMap { u in [-s, s].map { v in (a + u * direction, b + v * direction) } }
        default: return []
        }
    }

    static func contains(_ point: Point2, inside curves: [Curve]) -> Bool {
        let bearings = curves.flatMap { [$0.point(.start), $0.point(.end)].compactMap { $0 } }.map { vertex in
            let delta = vertex - point
            return Curve.positiveAngle(atan2(delta.y, delta.x)).truncatingRemainder(dividingBy: .pi)
        }.sorted()
        guard let firstBearing = bearings.first else { return false }
        let gaps = zip(bearings, Array(bearings.dropFirst()) + [firstBearing + .pi])
        guard let (first, last) = gaps.max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) else { return false }
        let heading = (first + last) * 0.5, direction = SketchGeometry2D.unitDirection(heading), across = SketchGeometry2D.perp(direction)
        func local(_ p: Point2) -> Point2 { let d = p - point; return Point2(simd_dot(d, direction), simd_dot(d, across)) }

        var hits = 0
        for curve in curves {
            switch curve {
            case .line(let start, let end):
                let a = local(start), b = local(end)
                if (a.y > 0) != (b.y > 0), a.x - (b.x - a.x) * a.y / (b.y - a.y) > 0 { hits += 1 }
            case .arc(let center, let radius, let start, let sweep):
                let center = local(center), start = start - heading
                var cuts = [0.0, 1.0]
                for angle in [Double.pi / 2, 3 * Double.pi / 2] {
                    let parameter = Curve.positiveAngle(sweep > 0 ? angle - start : start - angle) / abs(sweep)
                    if parameter > 0, parameter < 1 { cuts.append(parameter) }
                }
                cuts.sort()
                for (a, b) in zip(cuts, cuts.dropFirst()) {
                    let first = center.y + radius * sin(start + a * sweep), last = center.y + radius * sin(start + b * sweep)
                    guard (first > 0) != (last > 0) else { continue }
                    let height = abs(center.y), width = sqrt(max(0, (radius - height) * (radius + height)))
                    if center.x + (cos(start + (a + b) * 0.5 * sweep) >= 0 ? width : -width) > 0 { hits += 1 }
                }
            case .circle(let center, let radius): if simd_distance(point, center) < radius { hits += 1 }
            case .point, .spline: return false
            }
        }
        return !hits.isMultiple(of: 2)
    }
}

private struct ConnectedSketchPath {
    enum Purpose: Equatable { case thinWall, closingEdge }

    private struct Endpoint: Hashable {
        let entityIndex: Int, role: SketchRef.Role
        var opposite: Self { .init(entityIndex: entityIndex, role: role.oppositeEndpoint) }
    }

    private struct Span {
        let source: CADID, entry: SketchRef.Role, curve: Curve
        func offset(_ curve: Curve, left: Bool) -> SketchEntity {
            ConnectedSketchPath.entity(curve, source: source, role: left == (entry == .start) ? "left" : "right")
        }
        func cap(_ curve: Curve, atEntry: Bool) -> SketchEntity {
            ConnectedSketchPath.entity(curve, source: source, role: atEntry == (entry == .start) ? "cap-start" : "cap-end")
        }
    }

    private let spans: [Span], closed: Bool
    private static let tolerance = SketchSolver.linearTolerance

    var wallPath: (closed: Bool, anchor: CADID?) { (closed, closed ? nil : spans.first?.source) }

    private static func mappingError(_ error: ThinWallProfileError, _ body: () throws -> Void) throws {
        do { try body() } catch { throw error }
    }

    init(entities: [SketchEntity], space: SketchCoordinateSpace, purpose: Purpose = .thinWall) throws {
        let disconnected = ThinWallProfileError.path("Join the endpoints into one connected, unbranched path.")
        let unsupported = ThinWallProfileError.path("Use whole lines and circular arcs, or one standalone circle.")
        guard (purpose == .thinWall ? 1...64 : 2...256).contains(entities.count) else {
            if purpose == .thinWall { throw ThinWallProfileError.path("Use a single path of 1 to 64 curves for Thin Wall.") }
            throw disconnected
        }
        guard Set(entities.map(\.id)).count == entities.count else { throw disconnected }
        let sources = entities.sorted { $0.id < $1.id }
        let endpoints = try sources.enumerated().flatMap { index, entity -> [(end: Endpoint, point: Point2)] in
            guard entity.curve.kind == .line || entity.curve.kind == .arc else { throw unsupported }
            guard entity.curve.isValid(in: space), entity.curve.offsetFits(in: space),
                  entity.curve.kind != .arc || entity.curve.trimLength >= SketchConstraint.linearDimensionRange.lowerBound,
                  let start = entity.curve.point(.start), let end = entity.curve.point(.end) else {
                throw ThinWallProfileError.path("Keep the path inside the sketch bounds and remove very short curves.")
            }
            guard !SketchGeometry2D.near(start, end) else {
                throw ThinWallProfileError.path("Separate the path endpoints or use a circle for a full turn.")
            }
            return [(.init(entityIndex: index, role: .start), start), (.init(entityIndex: index, role: .end), end)]
        }

        var joints: [Endpoint: Endpoint] = [:]
        let sorted = endpoints.indices.sorted { endpoints[$0].point.x < endpoints[$1].point.x }
        for (index, first) in sorted.enumerated() {
            let endpoint = endpoints[first]
            for second in sorted.dropFirst(index + 1) {
                let other = endpoints[second]
                if other.point.x - endpoint.point.x > Self.tolerance { break }
                guard SketchGeometry2D.near(endpoint.point, other.point) else { continue }
                guard joints[endpoint.end] == nil, joints[other.end] == nil else {
                    throw ThinWallProfileError.path("Remove branches so each joined endpoint meets only one other endpoint.")
                }
                joints[endpoint.end] = other.end; joints[other.end] = endpoint.end
            }
        }
        let free = endpoints.map(\.end).filter { joints[$0] == nil }, closed = free.isEmpty
        if purpose == .closingEdge && closed { throw disconnected }
        guard closed || free.count == 2, let first = free.first ?? endpoints.first?.end else { throw disconnected }
        var spans: [Span] = [], visited: Set<Int> = [], next: Endpoint? = first
        while let entry = next, visited.insert(entry.entityIndex).inserted {
            let source = sources[entry.entityIndex]
            spans.append(.init(source: source.id, entry: entry.role,
                               curve: entry.role == .start ? source.curve : source.curve.trimmed(from: 1, to: 0)))
            next = joints[entry.opposite]
        }
        guard spans.count == sources.count, next == (closed ? first : nil) else { throw disconnected }
        if purpose == .thinWall {
            let crossed = "The path touches or crosses itself. Remove intersections and overlaps."
            try Self.mappingError(.path(crossed)) { try OffsetOutline.requireSimple(spans.map(\.curve), closed: closed, message: crossed) }
        }
        self.spans = spans; self.closed = closed
    }

    func closingEdge(in space: SketchCoordinateSpace) throws -> SketchClosingEdgeProposal {
        let invalid = SketchError.invalid("Choose one open profile with an unobstructed closing edge.")
        guard !closed, let first = spans.first, let last = spans.last,
              let start = first.curve.point(.start), let end = last.curve.point(.end), !SketchGeometry2D.near(start, end) else { throw invalid }
        let edge = Curve.line(end, start)
        guard edge.isValid(in: space) else { throw invalid }
        let profile = spans.map(\.curve) + [edge]
        try OffsetOutline.requireSimple(profile, message: invalid.localizedDescription)
        let area = OffsetOutline.signedArea(profile)
        guard area.isFinite, abs(area) > Self.tolerance * Self.tolerance else { throw invalid }
        return .init(first: first.source.ref(first.entry), second: last.source.ref(last.entry.oppositeEndpoint), start: start, end: end)
    }

    private func wallOffsets(thickness: Double, placement: ThinWallPlacement, anchor: CADID?, area: Double) throws -> (left: Double, right: Double) {
        if closed {
            let offsets = try placement.closedOffsets(thickness: thickness, anchor: anchor)
            guard abs(area) > Self.tolerance * Self.tolerance else { throw ThinWallProfileError.path("The closed path must enclose an area.") }
            return area > 0 ? (offsets.inside, offsets.outside) : (offsets.outside, offsets.inside)
        }
        switch placement {
        case .centered:
            guard anchor == nil else { throw ThinWallProfileError.path("A centered wall does not use a direction anchor.") }
            return (thickness / 2, thickness / 2)
        case .left, .right:
            guard let anchor, let span = spans.first(where: { $0.source == anchor }) else {
                throw ThinWallProfileError.path("The wall direction needs a curve on this path. Choose the wall side again.")
            }
            return ((placement == .left) == (span.entry == .start)) ? (thickness, 0) : (0, thickness)
        case .inside, .outside: throw ThinWallProfileError.path("Choose Centered, Left, or Right for an open wall.")
        }
    }

    func section(thickness: Double, placement: ThinWallPlacement, anchor: CADID?, space: SketchCoordinateSpace) throws -> [SketchEntity] {
        let original = spans.map(\.curve), area = closed ? OffsetOutline.signedArea(original) : 0
        let offsets = try wallOffsets(thickness: thickness, placement: placement, anchor: anchor, area: area)
        let collision = "The wall touches or crosses the path or itself. Use a smaller thickness."
        func side(_ distance: Double) throws -> [Curve] {
            guard distance != 0 else { return original }
            let shifted: [Curve]
            do { shifted = try OffsetOutline.shifted(original, left: distance, closed: closed, space: space) }
            catch let failure as OffsetOutline.ShiftFailure { throw failure.thinWallError }
            try Self.mappingError(.thickness(collision)) { try OffsetOutline.requireClear(shifted, from: original, message: collision) }
            return shifted
        }
        let left = try side(offsets.left), right = try side(-offsets.right)
        let leftSide = zip(spans, left).map { $0.offset($1, left: true) }
        if closed {
            try Self.validateLoops(path: original, area: area, left: left, right: right, placement: placement)
            return leftSide + zip(spans, right).map { $0.offset($1, left: false) }
        }
        let tooShort = ThinWallProfileError.thickness("An end cap is too short. Increase the thickness.")
        guard let first = spans.first, let last = spans.last,
              let leftStart = left.first?.point(.start), let rightStart = right.first?.point(.start),
              let leftEnd = left.last?.point(.end), let rightEnd = right.last?.point(.end) else { throw tooShort }
        let startCap = Curve.line(rightStart, leftStart), endCap = Curve.line(leftEnd, rightEnd)
        guard startCap.isValid(in: space), endCap.isValid(in: space) else { throw tooShort }
        let rightSide = zip(spans, right).reversed().map { $0.offset($1.trimmed(from: 1, to: 0), left: false) }
        let section = leftSide + [last.cap(endCap, atEntry: false)] + rightSide + [first.cap(startCap, atEntry: true)]
        let boundary = section.map(\.curve)
        try Self.mappingError(.thickness(collision)) { try OffsetOutline.requireSimple(boundary, message: collision) }
        guard abs(OffsetOutline.signedArea(boundary)) > Self.tolerance * Self.tolerance else {
            throw ThinWallProfileError.thickness("The wall area collapses. Change the path or use a smaller thickness.")
        }
        return section
    }

    private static func validateLoops(path: [Curve], area: Double, left: [Curve], right: [Curve], placement: ThinWallPlacement) throws {
        let (inner, outer) = area > 0 ? (left, right) : (right, left), orientation = area > 0 ? 1.0 : -1.0
        let innerArea = OffsetOutline.signedArea(inner) * orientation, outerArea = OffsetOutline.signedArea(outer) * orientation
        guard innerArea > tolerance * tolerance, outerArea > innerArea,
              let inside = inner.first?.point(.start), let centerline = path.first?.point(.start),
              placement == .outside || (innerArea < abs(area) && OffsetOutline.contains(inside, inside: path)),
              placement == .inside || (outerArea > abs(area) && OffsetOutline.contains(centerline, inside: outer)) else {
            throw ThinWallProfileError.thickness("The wall closes the inside of the path. Use a smaller thickness.")
        }
        let collision = "The wall touches or crosses itself. Use a smaller thickness."
        try mappingError(.thickness(collision)) {
            try OffsetOutline.requireSimple(inner, message: collision)
            try OffsetOutline.requireSimple(outer, message: collision)
            try OffsetOutline.requireClear(inner, from: outer, message: collision)
        }
    }

    static func entity(_ curve: Curve, source: CADID, role: String) -> SketchEntity {
        SketchEntity(curve, id: .derived(from: "org.maccad.thin-wall/\(source)/\(role)"))
    }
}

// MARK: - Trim, Extend, and Snap Intersections

extension Curve {
    /// Returns points attaining the cubic spline's extrema along the supplied directions.
    public func splineExtrema(along directions: [Point2],
                              retainedBy halfPlane: (normal: Point2, offset: Double)? = nil) -> [Point2]? {
        guard case .spline(let a, let b, let c, let d) = self else { return nil }
        let spline = TrimSpline(a, b, c, d)
        var parameters = [0.0, 1.0]
        for direction in directions {
            let projection = BernsteinPolynomial(0, simd_dot(b - a, direction), simd_dot(c - a, direction), simd_dot(d - a, direction))
            parameters += projection.derivative.roots.filter { $0 > 0 && $0 < 1 }
        }
        if let halfPlane {
            let side = BernsteinPolynomial(simd_dot(a, halfPlane.normal) - halfPlane.offset,
                                           simd_dot(b, halfPlane.normal) - halfPlane.offset,
                                           simd_dot(c, halfPlane.normal) - halfPlane.offset,
                                           simd_dot(d, halfPlane.normal) - halfPlane.offset)
            parameters = parameters.filter { side.value(at: $0) >= 0 } + side.roots
        }
        return parameters.map(spline.point(at:))
    }

    fileprivate func outlineTangent(at role: SketchRef.Role) -> Point2? {
        switch self {
        case .line(let start, let end): return simd_normalize(end - start)
        case .arc(_, _, let start, let sweep):
            let angle = role == .end ? start + sweep : start
            return (sweep > 0 ? 1 : -1) * Point2(-sin(angle), cos(angle))
        case .point, .circle, .spline: return nil
        }
    }

    fileprivate var outlineAngleSpans: [ClosedRange<Double>] {
        let turn = 2 * Double.pi
        switch self {
        case .circle: return [0...turn]
        case .arc(_, _, let start, let sweep):
            let first = Self.positiveAngle(sweep > 0 ? start : start + sweep), end = first + abs(sweep)
            return end > turn ? [first...turn, 0...(end - turn)] : [first...end]
        case .point, .line, .spline: return []
        }
    }

    func offsetFits(in space: SketchCoordinateSpace) -> Bool {
        guard let center = point(.center), let radius else { return true }
        if let start = point(.start), !space.contains(start) { return false }
        if let end = point(.end), !space.contains(end) { return false }
        return SketchGeometry2D.cardinalDirections.allSatisfy {
            let pt = center + radius * $0.direction
            return trimParameter(at: pt) == nil || space.contains(pt)
        }
    }

    func requireClearOfLinkedOutlines(_ outlines: [Curve], for copy: String) throws {
        try OffsetOutline.requireClear([self], from: outlines, message: "\(copy) would touch or cross a linked offset outline.")
    }

    fileprivate func outlineDistance(to point: Point2) -> Double {
        if case .spline(let a, let b, let c, let d) = self {
            let spline = TrimSpline(a, b, c, d)
            return simd_distance(point, spline.point(at: spline.closestParameter(to: point)))
        }
        return distance(to: point)
    }
}

public extension SketchDraft {
    func trimPlan(for entity: CADID) throws -> SketchTrimPlan {
        try requireUnlinkedForEdit([entity], action: "trimming")
        guard let source = entities.first(where: { $0.id == entity }), source.curve.isValid(in: coordinateSpace),
              let support = source.curve.trimSupport else {
            throw SketchError.invalid("Select a sketch curve to trim.")
        }
        let curve = source.curve, sourceBounds = curve.boundingBox, aabbMargin = 2 * SketchSolver.linearTolerance
        let parameterTolerance = SketchSolver.linearTolerance / curve.trimLength, closed = curve.kind == .circle
        var intersections: [(parameter: Double, boundary: SketchEntity)] = []
        for other in entities where other.id != entity && other.curve.isValid(in: coordinateSpace) {
            guard let boundary = other.curve.trimSupport, sourceBounds.overlaps(other.curve.boundingBox, margin: aabbMargin) else { continue }
            if case .spline(let first) = support, case .spline(let second) = boundary {
                intersections += try first.intersectionParameters(with: second).map { ($0.first, other) }
            } else {
                for point in try support.intersections(with: boundary) {
                    if let parameter = curve.trimParameter(at: point), other.curve.trimParameter(at: point) != nil {
                        intersections.append((parameter, other))
                    }
                }
            }
        }
        var stops: [SketchTrimPlan.Stop] = []
        for (parameter, boundary) in intersections.sorted(by: { $0.parameter < $1.parameter }) {
            if !closed, parameter <= parameterTolerance || parameter >= 1 - parameterTolerance { continue }
            if let last = stops.indices.last, parameter - stops[last].parameter <= parameterTolerance {
                stops[last].add(boundary)
            } else { stops.append(.init(parameter: parameter, boundaries: [boundary])) }
        }
        if closed, stops.count > 1, let first = stops.first, let last = stops.last,
           1 - last.parameter + first.parameter <= parameterTolerance {
            stops.removeLast()
            for boundary in last.boundaries { stops[0].add(boundary) }
        }
        guard stops.count >= (closed ? 2 : 1) else {
            throw SketchError.invalid(closed ? "A circle needs two distinct intersections to trim."
                                            : "The curve needs an intersection between its endpoints to trim.")
        }
        let affected = constraints.filter { $0.refs.contains { $0.entityId == entity } }
        var incidencePoints: [CADID: Point2] = [:]
        for constraint in affected where constraint.kind == .pointOnCurve && constraint.refs.count == 2
            && constraint.refs[1] == entity.ref(.entity) {
            incidencePoints[constraint.id] = point(constraint.refs[0])
        }
        return SketchTrimPlan(source: source, stops: stops, parameterTolerance: parameterTolerance,
                              coordinateSpace: coordinateSpace, constraints: affected,
                              incidencePoints: incidencePoints, generated: linkedGeneratedEntities)
    }

    func previewTrim(_ entity: CADID, near cursor: Point2) throws -> SketchTrim {
        try trimPlan(for: entity).preview(near: cursor)
    }

    private mutating func releaseConstraints(_ released: [SketchConstraint], allowed: Bool, message: String) throws {
        guard allowed || released.isEmpty else { throw SketchError.invalid(message) }
        let ids = Set(released.map(\.id))
        constraints.removeAll { ids.contains($0.id) }
    }

    @discardableResult
    mutating func applyTrim(_ trim: SketchTrim, releasingConstraints: Bool = false) throws -> [SketchConstraint] {
        guard let index = entities.firstIndex(where: { $0.id == trim.source.id }),
              (try? previewTrim(trim.source.id, near: trim.cursor)) == trim else {
            throw SketchError.invalid("The sketch changed. Choose the span to trim again.")
        }
        try releaseConstraints(trim.releasedConstraints, allowed: releasingConstraints,
                               message: "Review the affected constraints before trimming this span.")
        let retained = trim.fragments.enumerated().map { offset, fragment in
            SketchEntity(fragment.curve, construction: trim.source.construction, id: offset == 0 ? trim.source.id : CADID())
        }
        if retained.count > 1, let last = retained.last {
            let oldEnd = trim.source.ref(.end), newEnd = last.ref(.end)
            for i in constraints.indices { constraints[i].refs = constraints[i].refs.map { $0 == oldEnd ? newEnd : $0 } }
        }
        for i in constraints.indices {
            if let fragment = trim.retainedIncidences[constraints[i].id] {
                constraints[i].refs[1] = retained[fragment].ref(.entity)
            }
        }
        var joints: [SketchConstraint] = []
        for (fragment, replacement) in zip(trim.fragments, retained) {
            for (role, boundary) in [(SketchRef.Role.start, fragment.startBoundary), (.end, fragment.endBoundary)] {
                if let boundary { joints.append(boundaryJoint(from: replacement.ref(role), to: boundary)) }
            }
        }
        entities.replaceSubrange(index...index, with: retained)
        return joints
    }

    func previewExtend(_ entity: CADID, endpoint: SketchRef.Role) throws -> SketchExtend {
        guard !linkedPatternEntities.contains(entity) else { throw SketchError.invalid("Extend the pattern source curve or make the pattern independent.") }
        guard !linkedMirrorEntities.contains(entity) else { throw SketchError.invalid("Extend the mirror source or make the mirrored copy independent.") }
        guard let source = entities.first(where: { $0.id == entity }), source.curve.isValid(in: coordinateSpace),
              let ray = SketchExtensionRay(source.curve, from: endpoint), let origin = source.curve.point(endpoint),
              let support = source.curve.trimSupport else {
            throw SketchError.invalid("Choose the start or end of a line or arc to extend.")
        }
        let affected = constraints.filter { $0.refs.contains { $0.entityId == entity } }
        guard !affected.contains(where: { $0.kind == .lockCurve }) else {
            throw SketchError.invalid("Make the projected edge independent before extending it.")
        }

        let tolerance = SketchSolver.linearTolerance, ends: [SketchRef.Role] = [.start, .end]
        let meets = SketchError.invalid("The selected endpoint already meets another curve.")
        var hits: [(travel: Double, boundary: SketchEntity)] = [], overlap = Double.infinity, fullTurn = false, tangent = false
        for other in entities where other.id != entity && other.curve.isValid(in: coordinateSpace) {
            guard let boundary = other.curve.trimSupport, ray.mayReach(other.curve.boundingBox, margin: 2 * tolerance) else { continue }
            if ends.contains(where: { other.curve.point($0).map { SketchGeometry2D.near($0, origin) } == true }) { throw meets }
            if let interval = ray.coincidentInterval(of: other.curve) {
                if interval.contains(0) || abs(interval.upperBound) <= tolerance { throw meets }
                if interval.lowerBound > 0 {
                    overlap = min(overlap, interval.lowerBound)
                    if case .arc = ray, interval.lowerBound <= ray.maximumTravel + tolerance {
                        if interval.lowerBound >= ray.maximumTravel - tolerance { fullTurn = true }
                        else { hits.append((interval.lowerBound, other)) }
                    }
                }
                continue
            }
            let points: [Point2]
            do { points = try support.intersections(with: boundary) }
            catch { throw SketchError.invalid("The continuation and another curve overlap within sketch precision.") }
            for point in points {
                guard let parameter = other.curve.trimParameter(at: point) else { continue }
                if SketchGeometry2D.near(point, origin) { throw meets }
                let travel = ray.travel(to: point)
                guard travel > tolerance, travel <= ray.maximumTravel + tolerance else { continue }
                if !ray.crosses(other.curve, at: point, parameter: parameter) { tangent = true }
                else if travel >= ray.maximumTravel - tolerance { fullTurn = true }
                else { hits.append((travel, other)) }
            }
        }
        guard let travel = hits.map(\.travel).min() else {
            if fullTurn { throw SketchError.invalid("An arc extension cannot make a full turn.") }
            if tangent { throw SketchError.invalid("The continuation needs a crossing boundary. A tangent contact cannot stop it.") }
            throw SketchError.invalid("No boundary crosses this endpoint’s continuation.")
        }
        guard travel <= overlap + tolerance else { throw SketchError.invalid("The extension would overlap another curve.") }
        let (added, replacement) = ray.curves(continuing: source.curve, endpoint: endpoint, travel: travel)
        guard replacement.isValid(in: coordinateSpace), let destination = replacement.point(endpoint),
              coordinateSpace.contains(destination) else {
            throw SketchError.invalid("The extended curve would exceed the sketch limits.")
        }
        let boundaryIDs = Set(hits.lazy.filter { $0.travel - travel <= tolerance }.map { $0.boundary.id })
        let boundaries = entities.filter { boundaryIDs.contains($0.id) }.sorted { $0.id < $1.id }
        let boundary = boundaryReference(at: destination, on: boundaries, excluding: linkedGeneratedEntities)
        let released = affected.filter { constraint in
            constraint.refs.contains { ref in
                ref.entityId == entity && (ref.role == endpoint || (ref.role == .entity && constraint.kind.dependsOnSpan && constraint.kind != .pointOnCurve))
            }
        }
        return SketchExtend(added: added, endpoint: endpoint, releasedConstraints: released,
                            boundaryEndpoint: boundary?.role.isEndpoint == true ? boundary : nil,
                            boundaryCurve: boundary?.role == .entity ? boundary : nil,
                            source: source, boundaries: boundaries, replacement: replacement)
    }

    @discardableResult
    mutating func applyExtend(_ plan: SketchExtend, releasingConstraints: Bool = false) throws -> [SketchConstraint] {
        guard let index = entities.firstIndex(where: { $0.id == plan.sourceID }),
              (try? previewExtend(plan.sourceID, endpoint: plan.endpoint)) == plan else {
            throw SketchError.invalid("The sketch changed. Choose the endpoint to extend again.")
        }
        try releaseConstraints(plan.releasedConstraints, allowed: releasingConstraints,
                               message: "Review the affected constraints before extending this endpoint.")
        entities[index] = SketchEntity(plan.replacement, construction: plan.source.construction, id: plan.sourceID)
        return (plan.boundaryEndpoint ?? plan.boundaryCurve).map { [boundaryJoint(from: plan.sourceID.ref(plan.endpoint), to: $0)] } ?? []
    }
}

private enum SketchExtensionRay {
    case line(origin: Point2, direction: Point2)
    case arc(center: Point2, radius: Double, angle: Double, direction: Double, maximumTravel: Double)

    init?(_ curve: Curve, from endpoint: SketchRef.Role) {
        guard endpoint.isEndpoint else { return nil }
        switch curve {
        case .line(let start, let end):
            self = endpoint == .start ? .line(origin: start, direction: simd_normalize(start - end))
                : .line(origin: end, direction: simd_normalize(end - start))
        case .arc(let center, let radius, let angle, let sweep):
            let forward = sweep > 0 ? 1.0 : -1.0
            self = .arc(center: center, radius: radius, angle: endpoint == .start ? angle : angle + sweep,
                        direction: endpoint == .start ? -forward : forward, maximumTravel: radius * (2 * .pi - abs(sweep)))
        case .point, .circle, .spline: return nil
        }
    }

    var maximumTravel: Double { if case .arc(_, _, _, _, let distance) = self { return distance }; return .infinity }

    func mayReach(_ box: AABB2D, margin: Double) -> Bool {
        switch self {
        case .arc(let center, let radius, _, _, _):
            return AABB2D(center: center, radius: radius).overlaps(box, margin: margin)
        case .line(let origin, let direction):
            let x = direction.x >= 0 ? box.high.x : box.low.x
            let y = direction.y >= 0 ? box.high.y : box.low.y
            return simd_dot(Point2(x, y) - origin, direction) >= -margin
        }
    }

    func travel(to point: Point2) -> Double {
        switch self {
        case .line(let origin, let direction): return simd_dot(point - origin, direction)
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
            case .point, .arc, .circle: return nil
            }
            let normal = SketchGeometry2D.perp(direction), relative = points.map { $0 - origin }
            guard relative.allSatisfy({ abs(simd_dot($0, normal)) <= 32 * Double.ulpOfOne * max(1, simd_length($0)) }) else { return nil }
            let polynomial = BernsteinPolynomial(relative.map { simd_dot($0, direction) })
            let extrema = ([0.0, 1] + polynomial.derivative.roots).map { polynomial.value(at: $0) }
            guard let first = extrema.min(), let last = extrema.max() else { return nil }
            return first...last
        case .arc(let center, let radius, let angle, let direction, _):
            switch curve {
            case .circle(let origin, let r): return Self.sameCircle(center, radius, origin, r) ? 0...(2 * .pi * radius) : nil
            case .arc(let origin, let r, let start, let sweep):
                guard Self.sameCircle(center, radius, origin, r) else { return nil }
                let entry = (sweep > 0) == (direction > 0) ? start : start + sweep
                let progress = Curve.positiveAngle(direction * (entry - angle)), turn = 2 * Double.pi
                let first = progress + abs(sweep) >= turn ? progress - turn : progress
                return (radius * first)...(radius * (first + abs(sweep)))
            case .point, .line, .spline: return nil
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
        case .arc(let center, _, _, _, _): tangent = SketchGeometry2D.perp(simd_normalize(point - center))
        }
        let other: Point2
        var spline: TrimSpline?
        switch curve {
        case .point: return false
        case .line(let start, let end): other = end - start
        case .circle(let center, _), .arc(let center, _, _, _): other = SketchGeometry2D.perp(point - center)
        case .spline(let a, let b, let c, let d):
            spline = TrimSpline(a, b, c, d)
            let remaining = 1 - parameter
            other = (b - a) * (remaining * remaining) + (c - b) * (2 * remaining * parameter) + (d - c) * (parameter * parameter)
        }
        let length = simd_length(other), normal = SketchGeometry2D.perp(tangent)
        if length > 0, abs(simd_dot(other / length, normal)) > SketchSolver.angularTolerance { return true }
        guard let spline, parameter > 0, parameter < 1 else { return false }

        var derivative: BernsteinPolynomial
        switch self {
        case .line(let origin, _):
            derivative = BernsteinPolynomial(simd_dot(spline.a - origin, normal), simd_dot(spline.b - origin, normal),
                                             simd_dot(spline.c - origin, normal), simd_dot(spline.d - origin, normal))
        case .arc(let center, let radius, _, _, _):
            derivative = spline.squaredDistancePolynomial(to: center, offset: -radius * radius)
        }
        for order in 1..<derivative.count {
            derivative = derivative.derivative
            if abs(derivative.value(at: parameter)) > 64 * Double.ulpOfOne * derivative.maxAbs {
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
        default: preconditionFailure("The continuation belongs to its source curve.")
        }
    }
}

extension Curve {
    public var supportsAnalyticSnap: Bool { analyticSnapSupport != nil }

    /// Finds isolated intersections on the actual segments or signed circular spans.
    public func finiteSnapIntersections(with other: Curve) -> [Point2] {
        guard let a = analyticSnapSupport, let b = other.analyticSnapSupport,
              boundingBox.overlaps(other.boundingBox, margin: 2 * SketchSolver.linearTolerance) else { return [] }
        let (first, second) = a.key <= b.key ? (a.curve, b.curve) : (b.curve, a.curve)
        let points = (try? first.intersections(with: second)) ?? []
        return Self.orderedSnapPoints(points.filter { containsSnapPoint($0) && other.containsSnapPoint($0) })
    }

    /// Returns contact points for straight lines from an external anchor to this circle or arc.
    public func externalTangentSnapPoints(from anchor: Point2) -> [Point2] {
        guard case .circle(let center, let radius)? = analyticSnapSupport?.curve,
              SketchCoordinateSpace.planarFace.contains(anchor) else { return [] }
        let outward = anchor - center, distance = hypot(outward.x, outward.y)
        guard distance - radius > 4 * max(distance.ulp, radius.ulp) else { return [] }
        let direction = outward / distance, ratio = radius / distance
        let foot = center + (radius * ratio) * direction
        let offset = (radius * sqrt((1 - ratio) * (1 + ratio))) * SketchGeometry2D.perp(direction)
        return Self.orderedSnapPoints([foot - offset, foot + offset].filter(containsSnapPoint))
    }

    private var analyticSnapSupport: (curve: TrimSupport, key: (Int, Double, Double, Double, Double))? {
        guard isValid(in: .planarFace) else { return nil }
        switch self {
        case .line(let start, let end): return (.line(start, end - start), (0, start.x, start.y, end.x, end.y))
        case .circle(let center, let radius), .arc(let center, let radius, _, _): return (.circle(center, radius), (1, center.x, center.y, radius, 0))
        case .point, .spline: return nil
        }
    }

    private static func orderedSnapPoints(_ points: [Point2]) -> [Point2] {
        points.filter(SketchCoordinateSpace.planarFace.contains).sorted { ($0.x, $0.y) < ($1.x, $1.y) }.reduce(into: []) { result, point in
            if let prior = result.last, SketchGeometry2D.near(prior, point) { return }
            result.append(point)
        }
    }

    private func containsSnapPoint(_ point: Point2) -> Bool {
        if (0...1).contains(trimParameter(for: point)) { return true }
        guard let start = self.point(.start), let end = self.point(.end) else { return false }
        let bounds = boundingBox
        let scale = max(1, abs(bounds.low.x), abs(bounds.low.y), abs(bounds.high.x), abs(bounds.high.y))
        return min(simd_distance(start, point), simd_distance(end, point)) <= 16 * scale.ulp
    }

    fileprivate var trimLength: Double {
        switch self {
        case .point: 0
        case .line(let a, let b): simd_distance(a, b)
        case .arc(_, let radius, _, let sweep): radius * abs(sweep)
        case .circle(_, let radius): 2 * .pi * radius
        case .spline(let a, let b, let c, let d): simd_distance(a, b) + simd_distance(b, c) + simd_distance(c, d)
        }
    }

    fileprivate var trimSupport: TrimSupport? {
        switch self {
        case .point: nil
        case .line(let a, let b): .line(a, b - a)
        case .arc(let center, let radius, _, _), .circle(let center, let radius): .circle(center, radius)
        case .spline(let a, let b, let c, let d): .spline(TrimSpline(a, b, c, d))
        }
    }

    func trimParameter(at point: Point2) -> Double? {
        if let start = self.point(.start), SketchGeometry2D.near(start, point) { return 0 }
        if let end = self.point(.end), SketchGeometry2D.near(end, point) { return 1 }
        if case .spline(let a, let b, let c, let d) = self {
            let spline = TrimSpline(a, b, c, d), parameter = spline.closestParameter(to: point)
            return SketchGeometry2D.near(point, spline.point(at: parameter)) ? parameter : nil
        }
        let parameter = trimParameter(for: point)
        return (0...1).contains(parameter) ? parameter : nil
    }

    fileprivate func closestTrimParameter(to point: Point2) -> Double {
        let parameter = trimParameter(for: point)
        if (0...1).contains(parameter) { return parameter }
        if case .line = self { return min(1, max(0, parameter)) }
        guard let start = self.point(.start), let end = self.point(.end) else { return 0 }
        return simd_distance(point, start) <= simd_distance(point, end) ? 0 : 1
    }

    fileprivate func trimParameter(for point: Point2) -> Double {
        switch self {
        case .point: return .infinity
        case .line(let a, let b):
            let tangent = b - a
            return simd_dot(point - a, tangent) / simd_length_squared(tangent)
        case .arc(let center, _, let start, let sweep):
            let delta = point - center, angle = atan2(delta.y, delta.x)
            return Self.positiveAngle(sweep > 0 ? angle - start : start - angle) / abs(sweep)
        case .circle(let center, _):
            let delta = point - center
            return Self.positiveAngle(atan2(delta.y, delta.x)) / (2 * .pi)
        case .spline(let a, let b, let c, let d): return TrimSpline(a, b, c, d).closestParameter(to: point)
        }
    }

    fileprivate func trimmed(from start: Double, to end: Double) -> Curve {
        switch self {
        case .point: return self
        case .line(let a, let b): return .line(a + (b - a) * start, a + (b - a) * end)
        case .arc(let center, let radius, let angle, let sweep):
            return .arc(center: center, radius: radius, startAngle: Self.positiveAngle(angle + sweep * start), sweep: sweep * (end - start))
        case .circle(let center, let radius):
            return .arc(center: center, radius: radius, startAngle: Self.positiveAngle(2 * .pi * start), sweep: 2 * .pi * (end - start))
        case .spline(let a, let b, let c, let d):
            let (prefix, _) = TrimSpline(a, b, c, d).split(at: end)
            let (_, fragment) = prefix.split(at: start / end)
            return .spline(start: fragment.a, control1: fragment.b, control2: fragment.c, end: fragment.d)
        }
    }

    func supportIntersections(with other: Curve) throws -> [Point2] {
        guard let first = trimSupport, let second = other.trimSupport else { return [] }
        return try first.intersections(with: second)
    }
}

private enum TrimSupport {
    case line(Point2, Point2), circle(Point2, Double), spline(TrimSpline)

    func intersections(with other: TrimSupport) throws -> [Point2] {
        switch (self, other) {
        case (.line(let a, let first), .line(let b, let second)):
            let u = simd_normalize(first), v = simd_normalize(second), determinant = SketchGeometry2D.cross(u, v)
            guard abs(determinant) > 1e-12 else { return [] }
            return [a + u * (SketchGeometry2D.cross(b - a, v) / determinant)]
        case (.line(let origin, let span), .circle(let center, let radius)),
             (.circle(let center, let radius), .line(let origin, let span)):
            let length = simd_length(span), direction = span / length, relative = center - origin
            let left = span.x * relative.y, right = span.y * relative.x
            let signedOffset = (left - right) / length, offset = abs(signedOffset), gap = radius - offset
            let roundoff = 2 * ((left.ulp + right.ulp) / length + max(offset.ulp, radius.ulp))
            guard gap >= -roundoff else { return [] }
            let foot = center - signedOffset * SketchGeometry2D.perp(direction)
            guard gap > roundoff else { return [foot] }
            let step = sqrt(gap * (radius + offset))
            return [foot - step * direction, foot + step * direction]
        case (.circle(let a, let r), .circle(let b, let s)):
            let separation = simd_distance(a, b), outer = r + s - separation, inner = separation - abs(r - s)
            let roundoff = 4 * max(abs(a.x), abs(a.y), abs(b.x), abs(b.y), separation, r, s).ulp
            guard separation > roundoff, outer >= -roundoff, inner >= -roundoff else { return [] }
            let direction = (b - a) / separation
            guard outer > roundoff, inner > roundoff else { return [a + (outer <= roundoff || r > s ? r : -r) * direction] }
            let offset = ((r - s) * (r + s) + separation * separation) / (2 * separation)
            let foot = a + offset * direction, step = sqrt(max(0, (r - offset) * (r + offset))), normal = SketchGeometry2D.perp(direction)
            return [foot - step * normal, foot + step * normal]
        case (.spline(let spline), .line(let origin, let span)), (.line(let origin, let span), .spline(let spline)):
            let direction = simd_normalize(span), normal = SketchGeometry2D.perp(direction)
            let d0 = simd_dot(spline.a - origin, normal), d1 = simd_dot(spline.b - origin, normal)
            let d2 = simd_dot(spline.c - origin, normal), d3 = simd_dot(spline.d - origin, normal)
            guard abs(d0) > 1e-10 || abs(d1) > 1e-10 || abs(d2) > 1e-10 || abs(d3) > 1e-10 else {
                let (low, high) = spline.projectionRange(from: origin, along: direction)
                if high < 0 || low > simd_length(span) { return [] }
                throw SketchError.invalid("An overlapping line and spline do not define a trim point.")
            }
            return BernsteinPolynomial(d0, d1, d2, d3).roots.map { spline.point(at: $0) }
        case (.spline(let spline), .circle(let center, let radius)), (.circle(let center, let radius), .spline(let spline)):
            return spline.intersections(withCircleAt: center, radius: radius)
        case (.spline(let first), .spline(let second)):
            return try first.intersectionParameters(with: second).map { first.point(at: $0.first) }
        }
    }
}

// MARK: - Cubic Spline Intersections and Stack-Allocated Bernstein Polynomial

private struct TrimSpline {
    let a: Point2, b: Point2, c: Point2, d: Point2
    init(_ a: Point2, _ b: Point2, _ c: Point2, _ d: Point2) { self.a = a; self.b = b; self.c = c; self.d = d }

    func split(at parameter: Double) -> (TrimSpline, TrimSpline) {
        let (first, second) = Curve.splitCubic(a, b, c, d, at: parameter)
        return (.init(first.a, first.b, first.c, first.d), .init(second.a, second.b, second.c, second.d))
    }

    func point(at parameter: Double) -> Point2 { parameter == 0 ? a : (parameter == 1 ? d : split(at: parameter).0.d) }

    func squaredDistancePolynomial(to point: Point2, offset: Double = 0) -> BernsteinPolynomial {
        let r0 = a - point, r1 = b - point, r2 = c - point, r3 = d - point
        return BernsteinPolynomial(
            simd_dot(r0, r0) + offset, simd_dot(r0, r1) + offset,
            (6 * simd_dot(r0, r2) + 9 * simd_dot(r1, r1)) / 15 + offset,
            (2 * simd_dot(r0, r3) + 18 * simd_dot(r1, r2)) / 20 + offset,
            (6 * simd_dot(r1, r3) + 9 * simd_dot(r2, r2)) / 15 + offset,
            simd_dot(r2, r3) + offset, simd_dot(r3, r3) + offset
        )
    }

    func closestParameter(to point: Point2) -> Double {
        let stationary = squaredDistancePolynomial(to: point).derivative.roots
        var best = 0.0, distance = simd_distance_squared(a, point)
        for parameter in stationary + [1] {
            let candidate = simd_distance_squared(self.point(at: parameter), point)
            if candidate < distance { distance = candidate; best = parameter }
        }
        return best
    }

    private var bounds: AABB2D {
        AABB2D(low: simd_min(simd_min(a, b), simd_min(c, d)), high: simd_max(simd_max(a, b), simd_max(c, d)))
    }

    func projectionRange(from origin: Point2, along axis: Point2) -> (min: Double, max: Double) {
        let p0 = simd_dot(a - origin, axis), p1 = simd_dot(b - origin, axis)
        let p2 = simd_dot(c - origin, axis), p3 = simd_dot(d - origin, axis)
        return (min(min(p0, p1), min(p2, p3)), max(max(p0, p1), max(p2, p3)))
    }

    private var maximumCoordinate: Double {
        max(max(max(abs(a.x), abs(a.y)), max(abs(b.x), abs(b.y))), max(max(abs(c.x), abs(c.y)), max(abs(d.x), abs(d.y))))
    }

    func intersections(withCircleAt center: Point2, radius: Double) -> [Point2] {
        let tolerance = SketchSolver.linearTolerance
        var pending = [(self, 0)], points: [Point2] = []
        while let (curve, depth) = pending.popLast() {
            let box = curve.bounds
            let nearest = simd_clamp(center, box.low, box.high)
            let farthest = simd_max(simd_abs(box.low - center), simd_abs(box.high - center))
            guard simd_distance(nearest, center) <= radius + tolerance, simd_length(farthest) >= radius - tolerance else { continue }
            if depth == 32 || simd_length(box.high - box.low) <= 4 * radius {
                points += curve.squaredDistancePolynomial(to: center, offset: -radius * radius).roots.map { curve.point(at: $0) }
            } else {
                let (left, right) = curve.split(at: 0.5)
                pending += [(right, depth + 1), (left, depth + 1)]
            }
        }
        return points
    }

    func intersectionParameters(with other: TrimSpline) throws -> [(first: Double, second: Double)] {
        let overlap = SketchError.invalid("Overlapping or numerically indistinguishable spline spans do not define a trim point.")
        if (a == other.a && b == other.b && c == other.c && d == other.d)
            || (a == other.d && b == other.c && c == other.b && d == other.a) { throw overlap }
        if let roots = sharedProjectionIntersections(with: other) { return roots }
        let first = relative(to: a), second = other.relative(to: a)
        let roundoff = max(16 * max(first.maximumCoordinate, second.maximumCoordinate).ulp, 1e-14)

        var pending = [(SplineTrimSpan(first), SplineTrimSpan(second), 0)]
        var intersections: [(first: Double, second: Double)] = [], checks = 0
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
                let (before, after) = left.split(); pending += [(after, right, depth + 1), (before, right, depth + 1)]
            } else {
                let (before, after) = right.split(); pending += [(left, after, depth + 1), (left, before, depth + 1)]
            }
        }

        let firstTolerance = 4 * roundoff / first.hullSize, secondTolerance = 4 * roundoff / second.hullSize
        var distinct: [(first: Double, second: Double)] = []
        for hit in intersections.sorted(by: { ($0.first, $0.second) < ($1.first, $1.second) }) {
            guard !distinct.contains(where: { abs($0.first - hit.first) <= firstTolerance && abs($0.second - hit.second) <= secondTolerance }) else { continue }
            guard simd_distance(first.point(at: hit.first), second.point(at: hit.second)) <= 4 * roundoff, distinct.count < 9 else { throw overlap }
            distinct.append(hit)
        }
        return distinct
    }

    private var controlPoints: [Point2] { [a, b, c, d] }

    private func sharedProjectionIntersections(with other: TrimSpline) -> [(first: Double, second: Double)]? {
        let first = controlPoints, second = other.controlPoints
        for axis in 0..<2 {
            let projected = first.map { $0[axis] }, rising = projected[0] < projected[3]
            guard projected[0] != projected[3], zip(projected, projected.dropFirst()).allSatisfy({ rising ? $0 <= $1 : $0 >= $1 }) else { continue }
            let opposite = second.map { $0[axis] }, reverse = projected.reversed().elementsEqual(opposite)
            guard projected == opposite || reverse else { continue }
            let aligned = reverse ? Array(second.reversed()) : second
            return BernsteinPolynomial(zip(first, aligned).map { $0[1 - axis] - $1[1 - axis] }).roots.map { ($0, reverse ? 1 - $0 : $0) }
        }
        return sharedObliqueProjectionIntersections(with: other)
    }

    private func sharedObliqueProjectionIntersections(with other: TrimSpline) -> [(first: Double, second: Double)]? {
        func exactDifference(_ a: Point2, _ b: Point2) -> Point2? {
            let difference = a - b, recoveredB = a - difference
            return (a - (difference + recoveredB)) + (recoveredB - b) == .zero ? difference : nil
        }
        let first = controlPoints, second = other.controlPoints
        let edges = zip(first, first.dropFirst()).compactMap(exactDifference)
        guard edges.count == 3 else { return nil }
        for reversed in [false, true] {
            let differences = zip(first, reversed ? Array(second.reversed()) : second).compactMap(exactDifference)
            guard differences.count == 4, let normal = differences.first(where: { $0 != .zero }),
                  differences.allSatisfy({ cross2DExact(normal, $0) == 0 }) else { continue }
            let signs = edges.map { let v = cross2DExact(normal, $0); return v == 0 ? 0 : (v < 0 ? -1 : 1) }
            guard (signs.contains(1) && !signs.contains(-1)) || (signs.contains(-1) && !signs.contains(1)) else { continue }
            let component = abs(normal.x) >= abs(normal.y) ? 0 : 1
            return BernsteinPolynomial(differences.map { $0[component] }).roots.map { ($0, reversed ? 1 - $0 : $0) }
        }
        return nil
    }

    private func relative(to origin: Point2) -> TrimSpline { .init(a - origin, b - origin, c - origin, d - origin) }
    private var hullSize: Double { let box = bounds; return simd_length(box.high - box.low) }

    private func hullOverlaps(_ other: TrimSpline, roundoff: Double) -> Bool {
        guard bounds.overlaps(other.bounds, margin: roundoff) else { return false }
        func separated(by chord: Point2) -> Bool {
            guard simd_length_squared(chord) > 0 else { return false }
            let normal = simd_normalize(SketchGeometry2D.perp(chord))
            let axis = projectionRange(from: a, along: normal), opposite = other.projectionRange(from: a, along: normal)
            return axis.max + roundoff < opposite.min || opposite.max + roundoff < axis.min
        }
        return !separated(by: d - a) && !separated(by: other.d - other.a)
    }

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
            func slopeDifference(_ sample: TrimGraphSample) -> Double { first.slope(at: sample.first) - second.slope(at: sample.second) }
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
        return roots.map { (first.original($0.first), second.original($0.second)) }
    }
}

private struct SplineTrimSpan {
    let curve: TrimSpline, range: ClosedRange<Double>
    init(_ curve: TrimSpline, range: ClosedRange<Double> = 0...1) { self.curve = curve; self.range = range }
    func parameter(_ value: Double) -> Double { range.lowerBound.addingProduct(value, range.upperBound - range.lowerBound) }
    func split() -> (Self, Self) {
        let (before, after) = curve.split(at: 0.5), middle = parameter(0.5)
        return (.init(before, range: range.lowerBound...middle), .init(after, range: middle...range.upperBound))
    }
}

private struct TrimSplineGraph {
    private let curve: TrimSpline, d0: Point2, d1: Point2, d2: Point2, reversed: Bool

    init?(_ curve: TrimSpline, origin: Point2, axis: Point2) {
        let normal = SketchGeometry2D.perp(axis)
        func project(_ p: Point2) -> Point2 { let d = p - origin; return Point2(simd_dot(d, axis), simd_dot(d, normal)) }
        let p0 = project(curve.a), p1 = project(curve.b), p2 = project(curve.c), p3 = project(curve.d)
        let reverse = p0.x > p3.x
        let (q0, q1, q2, q3) = reverse ? (p3, p2, p1, p0) : (p0, p1, p2, p3)
        let d0 = 3 * (q1 - q0), d1 = 3 * (q2 - q1), d2 = 3 * (q3 - q2)
        guard q3.x > q0.x, d0.x >= 0, d1.x >= 0, d2.x >= 0 else { return nil }
        self.curve = .init(q0, q1, q2, q3); self.d0 = d0; self.d1 = d1; self.d2 = d2; self.reversed = reverse
    }

    var start: Double { curve.a.x }
    var end: Double { curve.d.x }
    func original(_ parameter: Double) -> Double { reversed ? 1 - parameter : parameter }
    func point(at parameter: Double) -> Point2 { curve.point(at: parameter) }

    private func derivative(at t: Double) -> Point2 {
        let left = d0 + t * (d1 - d0), right = d1 + t * (d2 - d1)
        return left + t * (right - left)
    }

    func slope(at parameter: Double) -> Double { let tangent = derivative(at: parameter); return tangent.y / tangent.x }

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
        var positive = true, negative = true, strictlyOrdered = false
        for a in [d0, d1, d2] {
            for b in [other.d0, other.d1, other.d2] {
                let determinant = cross2DExact(a, b)
                positive = positive && determinant >= 0; negative = negative && determinant <= 0
                strictlyOrdered = strictlyOrdered || determinant != 0
            }
        }
        return strictlyOrdered && (positive || negative)
    }

    var curvatureRange: ClosedRange<Double>? {
        let minimum = min(d0.x, min(d1.x, d2.x)), maximum = max(d0.x, max(d1.x, d2.x))
        guard minimum > 0 else { return nil }
        let s0 = 2 * (d1 - d0), s1 = 2 * (d2 - d1)
        var low = Double.infinity, high = -Double.infinity
        for a in [d0, d1, d2] {
            for b in [s0, s1] { let v = cross2DExact(a, b); low = min(low, v); high = max(high, v) }
        }
        let lower = low / pow(low < 0 ? minimum : maximum, 3), upper = high / pow(high < 0 ? maximum : minimum, 3)
        guard lower.isFinite, upper.isFinite else { return nil }
        return lower.nextDown...upper.nextUp
    }

    func isHorizontal(within tolerance: Double) -> Bool {
        abs(curve.b.y - curve.a.y) <= tolerance && abs(curve.c.y - curve.a.y) <= tolerance && abs(curve.d.y - curve.a.y) <= tolerance
    }
}

private struct TrimGraphSample {
    let x: Double, first: Double, second: Double, gap: Double

    static func bisect(from first: Self, to last: Self, sample: (Double) -> Self, value: (Self) -> Double) -> Self {
        var lower = first, upper = last
        let sign = value(first).sign
        for _ in 0..<54 {
            let x = lower.x + (upper.x - lower.x) * 0.5
            if x == lower.x || x == upper.x { break }
            let test = sample(x), y = value(test)
            if y == 0 { return test }
            if y.sign == sign { lower = test } else { upper = test }
        }
        return abs(value(lower)) <= abs(value(upper)) ? lower : upper
    }
}

private struct BernsteinPolynomial {
    private typealias Storage = (Double, Double, Double, Double, Double, Double, Double, Double)
    private static let zeroStorage: Storage = (0, 0, 0, 0, 0, 0, 0, 0)
    private var storage: Storage
    let count: Int

    init(_ c0: Double, _ c1: Double, _ c2: Double, _ c3: Double) { storage = (c0, c1, c2, c3, 0, 0, 0, 0); count = 4 }
    init(_ c0: Double, _ c1: Double, _ c2: Double, _ c3: Double, _ c4: Double, _ c5: Double, _ c6: Double) {
        storage = (c0, c1, c2, c3, c4, c5, c6, 0); count = 7
    }
    init(_ coefficients: [Double]) {
        precondition(coefficients.count <= 8)
        var s = Self.zeroStorage
        withUnsafeMutableBytes(of: &s) { let d = $0.bindMemory(to: Double.self); for i in coefficients.indices { d[i] = coefficients[i] } }
        storage = s; count = coefficients.count
    }
    private init(storage: Storage, count: Int) { self.storage = storage; self.count = count }

    var maxAbs: Double {
        var best = 0.0, copy = storage
        withUnsafeBytes(of: &copy) { raw in
            let buf = raw.bindMemory(to: Double.self)
            for i in 0..<count {
                let v = abs(buf[i])
                if !v.isFinite { best = .nan; return }
                if v > best { best = v }
            }
        }
        return best
    }

    var derivative: BernsteinPolynomial {
        guard count > 1 else { return BernsteinPolynomial(storage: Self.zeroStorage, count: 0) }
        let degree = Double(count - 1)
        var work = storage
        withUnsafeMutableBytes(of: &work) { raw in
            let b = raw.bindMemory(to: Double.self)
            for i in 0..<(count - 1) { b[i] = degree * (b[i + 1] - b[i]) }
        }
        return BernsteinPolynomial(storage: work, count: count - 1)
    }

    func value(at parameter: Double) -> Double {
        var work = storage
        let oneMinus = 1 - parameter
        return withUnsafeMutableBytes(of: &work) { raw in
            let buf = raw.bindMemory(to: Double.self)
            for end in stride(from: count - 1, to: 0, by: -1) {
                for index in 0..<end { buf[index] = oneMinus * buf[index] + parameter * buf[index + 1] }
            }
            return buf[0]
        }
    }

    var roots: [Double] {
        guard count > 1 else { return [] }
        let scale = maxAbs
        guard scale > 0, scale.isFinite else { return [] }
        let roundoff = 32 * scale * Double.ulpOfOne
        let stops = [0.0] + derivative.roots.filter { $0 > 0 && $0 < 1 } + [1.0]
        let samples = stops.map { ($0, value(at: $0)) }
        var roots = samples.filter { abs($0.1) <= roundoff }.map(\.0)
        for ((start, left), (end, right)) in zip(samples, samples.dropFirst()) {
            guard abs(left) > roundoff, abs(right) > roundoff, left.sign != right.sign else { continue }
            var low = start, high = end
            for _ in 0..<52 {
                let middle = (low + high) * 0.5
                if value(at: middle).sign == left.sign { low = middle } else { high = middle }
            }
            roots.append((low + high) * 0.5)
        }
        return roots.sorted()
    }
}

// MARK: - Selection Box and Area Helpers

public struct SketchSelectionBox: Sendable {
    public enum Mode: Sendable { case window, crossing }
    private let minimum: Point2, maximum: Point2

    public init(minimum: Point2, maximum: Point2) {
        let valid = Self.isFinite(minimum) && Self.isFinite(maximum)
        self.minimum = valid ? simd_min(minimum, maximum) : minimum
        self.maximum = valid ? simd_max(minimum, maximum) : maximum
    }

    /// Selects whole sketch entities in sketch order. The rectangle includes its boundary.
    public func hits(in entities: [SketchEntity], mode: Mode) -> [SketchRef] {
        guard Self.isFinite(minimum), Self.isFinite(maximum) else { return [] }
        return entities.compactMap { contains($0.curve, mode: mode) ? $0.wholeReference : nil }
    }

    public func closestVisiblePoint(on curve: Curve, to cursor: Point2, splineDeviation: Double) -> Point2? {
        switch curve {
        case .point(let position): return contains(position) ? position : nil
        case .line(let start, let end): return closestVisiblePoint(onLineFrom: start, to: end, near: cursor)
        case .circle(let center, let radius):
            return SelectionArc(center: center, radius: radius, start: 0, sweep: 2 * .pi).closestPoint(to: cursor, in: self)
        case .arc(let center, let radius, let start, let sweep):
            return SelectionArc(center: center, radius: radius, start: start, sweep: sweep).closestPoint(to: cursor, in: self)
        case .spline:
            guard let points = curve.splinePoints(maximumDeviation: splineDeviation) else { return nil }
            var nearest: Point2?, bestDistance = Double.infinity
            for (start, end) in zip(points, points.dropFirst()) {
                guard let point = closestVisiblePoint(onLineFrom: start, to: end, near: cursor) else { continue }
                let distance = simd_distance_squared(point, cursor)
                if distance < bestDistance { nearest = point; bestDistance = distance }
            }
            return nearest
        }
    }

    private static func isFinite(_ point: Point2) -> Bool { point.x.isFinite && point.y.isFinite }
    fileprivate func contains(_ point: Point2) -> Bool { contains(point.x, on: 0) && contains(point.y, on: 1) }
    fileprivate func contains(_ value: Double, on axis: Int, roundoff: Double = 0) -> Bool {
        minimum[axis] - roundoff <= value && value <= maximum[axis] + roundoff
    }
    private func contains(_ box: Self, roundoff: Point2 = .zero) -> Bool {
        (0..<2).allSatisfy { contains(box.minimum[$0], on: $0, roundoff: roundoff[$0]) && contains(box.maximum[$0], on: $0, roundoff: roundoff[$0]) }
    }
    private func overlaps(_ box: Self, roundoff: Point2 = .zero) -> Bool {
        (0..<2).allSatisfy { minimum[$0] - roundoff[$0] <= box.maximum[$0] && box.minimum[$0] <= maximum[$0] + roundoff[$0] }
    }
    fileprivate func sides(on axis: Int) -> [Double] { [minimum[axis], maximum[axis]] }
    private func matches(_ bounds: Self, mode: Mode, roundoff: Point2 = .zero, crosses: () -> Bool) -> Bool {
        contains(bounds, roundoff: roundoff) || (mode == .crossing && overlaps(bounds, roundoff: roundoff) && crosses())
    }

    private func contains(_ curve: Curve, mode: Mode) -> Bool {
        switch curve {
        case .point(let position): return contains(position)
        case .line(let start, let end):
            guard Self.isFinite(start), Self.isFinite(end) else { return false }
            return matches(Self(minimum: start, maximum: end), mode: mode) { lineInterval(from: start, to: end) != nil }
        case .circle(let center, let radius):
            guard Self.isFinite(center), radius.isFinite, radius >= 0 else { return false }
            return matches(Self(minimum: center - radius, maximum: center + radius), mode: mode) { intersectsCircle(center: center, radius: radius) }
        case .arc(let center, let radius, let start, let sweep):
            guard Self.isFinite(center), radius.isFinite, radius >= 0, start.isFinite, sweep.isFinite else { return false }
            let arc = SelectionArc(center: center, radius: radius, start: Curve.positiveAngle(start), sweep: sweep)
            return matches(arc.bounds, mode: mode, roundoff: arc.roundoff) { arc.intersects(self) }
        case .spline(let a, let b, let c, let d):
            guard Self.isFinite(a), Self.isFinite(b), Self.isFinite(c), Self.isFinite(d) else { return false }
            let spline = TrimSpline(a, b, c, d), hull = spline.selectionHull
            if contains(hull) { return true }
            guard overlaps(hull) else { return false }
            let roundoff = spline.selectionRoundoff
            return matches(spline.selectionBounds, mode: mode, roundoff: roundoff) { spline.intersects(self, roundoff: roundoff) }
        }
    }

    private func closestVisiblePoint(onLineFrom start: Point2, to end: Point2, near cursor: Point2) -> Point2? {
        guard let range = lineInterval(from: start, to: end) else { return nil }
        let direction = end - start, lengthSquared = simd_length_squared(direction)
        guard lengthSquared > 0 else { return start }
        let projected = simd_dot(cursor - start, direction) / lengthSquared
        return start + min(range.upperBound, max(range.lowerBound, projected)) * direction
    }

    private func lineInterval(from start: Point2, to end: Point2) -> ClosedRange<Double>? {
        var entry = 0.0, exit = 1.0
        for axis in 0..<2 {
            let span = end[axis] - start[axis]
            if span == 0 { guard contains(start[axis], on: axis) else { return nil }; continue }
            let first = (minimum[axis] - start[axis]) / span, last = (maximum[axis] - start[axis]) / span
            entry = max(entry, min(first, last)); exit = min(exit, max(first, last))
        }
        return entry <= exit ? entry...exit : nil
    }

    private func intersectsCircle(center: Point2, radius: Double) -> Bool {
        let nearest = simd_clamp(center, minimum, maximum)
        let farthest = Point2(abs(center.x - minimum.x) > abs(center.x - maximum.x) ? minimum.x : maximum.x,
                              abs(center.y - minimum.y) > abs(center.y - maximum.y) ? minimum.y : maximum.y)
        func distance(_ point: Point2) -> (value: Double, roundoff: Double) {
            let delta = point - center, d = hypot(delta.x, delta.y)
            return (d, 2 * max(radius.ulp, d.ulp, point.x.ulp, point.y.ulp, center.x.ulp, center.y.ulp))
        }
        let near = distance(nearest), far = distance(farthest)
        return near.value <= radius + near.roundoff && radius <= far.value + far.roundoff
    }
}

private struct SelectionArc {
    private static let turn = 2 * Double.pi
    let center: Point2, radius: Double, start: Double, sweep: Double
    var roundoff: Point2 { 4 * Point2(max(center.x.ulp, radius.ulp), max(center.y.ulp, radius.ulp)) }

    private func contains(_ angle: Double) -> Bool {
        let progress = Curve.positiveAngle(sweep >= 0 ? angle - start : start - angle), roundoff = 8 * Double.pi.ulp
        return progress <= abs(sweep) + roundoff || Self.turn - progress <= roundoff
    }
    private func point(at angle: Double) -> Point2 { SketchGeometry2D.arcPoint(center: center, radius: radius, angle: angle) }
    var bounds: SketchSelectionBox {
        let box = SketchGeometry2D.arcBounds(center: center, radius: radius, start: start, sweep: sweep, angleMargin: 8 * Double.pi.ulp)
        return SketchSelectionBox(minimum: box.low, maximum: box.high)
    }

    func intersects(_ box: SketchSelectionBox) -> Bool {
        box.contains(point(at: start)) || box.contains(point(at: start + sweep)) || !crossings(in: box).isEmpty
    }

    func closestPoint(to cursor: Point2, in box: SketchSelectionBox) -> Point2? {
        let delta = cursor - center, bearing = atan2(delta.y, delta.x)
        if contains(bearing) { let radial = point(at: bearing); if box.contains(radial) { return radial } }
        let endpoints = [point(at: start), point(at: start + sweep)].filter(box.contains)
        return (endpoints + crossings(in: box)).min { simd_distance_squared($0, cursor) < simd_distance_squared($1, cursor) }
    }

    private func crossings(in box: SketchSelectionBox) -> [Point2] {
        var points: [Point2] = []
        for axis in 0..<2 {
            let transverse = 1 - axis
            for side in box.sides(on: axis) {
                let offset = side - center[axis], gap = radius - abs(offset)
                guard gap >= -roundoff[axis] else { continue }
                let step = sqrt(max(0, gap) * (radius + abs(offset)))
                for other in [-step, step] where box.contains(center[transverse] + other, on: transverse, roundoff: roundoff[transverse]) {
                    guard contains(axis == 0 ? atan2(other, offset) : atan2(offset, other)) else { continue }
                    var pt = center; pt[axis] = side; pt[transverse] += other
                    points.append(pt)
                }
            }
        }
        return points
    }
}

private extension TrimSpline {
    var selectionHull: SketchSelectionBox { SketchSelectionBox(minimum: bounds.low, maximum: bounds.high) }

    var selectionRoundoff: Point2 {
        let box = bounds
        return 8 * Point2(max(box.low.x.ulp, box.high.x.ulp), max(box.low.y.ulp, box.high.y.ulp))
    }

    var selectionBounds: SketchSelectionBox {
        var lower = simd_min(a, d), upper = simd_max(a, d)
        for axis in 0..<2 {
            for t in BernsteinPolynomial(a[axis], b[axis], c[axis], d[axis]).derivative.roots where t > 0 && t < 1 {
                let coordinate = point(at: t)[axis]
                lower[axis] = min(lower[axis], coordinate); upper[axis] = max(upper[axis], coordinate)
            }
        }
        return SketchSelectionBox(minimum: lower, maximum: upper)
    }

    func intersects(_ box: SketchSelectionBox, roundoff: Point2) -> Bool {
        if box.contains(a) || box.contains(d) { return true }
        for axis in 0..<2 {
            let transverse = 1 - axis
            for side in box.sides(on: axis) {
                let o0 = a[axis] - side, o1 = b[axis] - side, o2 = c[axis] - side, o3 = d[axis] - side
                if o0 == 0 && o1 == 0 && o2 == 0 && o3 == 0 { return true }
                if BernsteinPolynomial(o0, o1, o2, o3).roots.contains(where: {
                    box.contains(point(at: $0)[transverse], on: transverse, roundoff: roundoff[transverse])
                }) { return true }
            }
        }
        return false
    }
}

extension Curve {
    /// Area inside one closed line/arc contour or a single circle.
    public static func enclosedArea(_ boundary: [Curve]) -> Double {
        if boundary.count == 1, case .circle(_, let radius) = boundary[0] { return .pi * radius * radius }
        return abs(OffsetOutline.signedArea(boundary))
    }

    /// Reuse the sketch kernel's contact tolerances for projected 3D sections.
    public static func checkedPolygonArea(_ points: [Point2]) throws -> Double {
        let edges = points.indices.map { Curve.line(points[$0], points[($0 + 1) % points.count]) }
        let message = "Each section must enclose area without touching or crossing itself."
        guard points.count >= 3, points.indices.allSatisfy({ simd_distance(points[$0], points[($0 + 1) % points.count]) > 1e-6 }) else {
            throw SketchError.invalid(message)
        }
        try OffsetOutline.requireSimple(edges, message: message)
        let area = OffsetOutline.signedArea(edges)
        guard abs(area) > 1e-8 else { throw SketchError.invalid(message) }
        return area
    }
}
