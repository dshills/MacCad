import simd

public enum SketchDirectTransformKind: Equatable, Sendable {
    case translate, deform
}

/// A direct manipulation captures a solved sketch and the original point at pointer-down.
/// Each proposed edit starts from that snapshot, so pointer motion never compounds edits.
public struct SketchDirectTransformPlan: Sendable {
    public let anchorPosition: Point2
    public let entityIDs: Set<CADID>
    public var lockedX: Bool { lockedAxes.contains(0) }
    public var lockedY: Bool { lockedAxes.contains(1) }

    fileprivate let kind: SketchDirectTransformKind
    fileprivate let source: SketchDraft
    fileprivate let axisGroups: [[SketchRef: Double]]
    fileprivate let lockedAxes: Set<Int>

    public func edit(to target: Point2) throws -> SketchDirectTransformEdit? {
        guard source.coordinateSpace.contains(target) else {
            throw SketchError.invalid("The pointer target is outside the sketch coordinate limits.")
        }
        var offset = target - anchorPosition
        for axis in 0..<2 {
            if abs(offset[axis]) <= SketchSolver.linearTolerance { offset[axis] = 0 }
            if offset[axis] != 0, lockedAxes.contains(axis) {
                let name = axis == 0 ? "X" : "Y"
                throw SketchError.invalid("\(name) movement is fixed by a point or dimension. Edit its constraint or expression.")
            }
        }
        guard offset != .zero else { return nil }

        var draft = source, moved = Set<CADID>()
        for index in draft.entities.indices where entityIDs.contains(draft.entities[index].id) {
            let entity = source.entities[index]
            let curve = switch kind {
            case .translate: entity.curve.translated(by: offset)
            case .deform: try deformedCurve(entity, offset: offset)
            }
            guard curve.isValid(in: source.coordinateSpace) else {
                throw SketchError.invalid("The proposed geometry exceeds the sketch coordinate or size limits.")
            }
            if curve != entity.curve {
                draft.entities[index].curve = curve
                moved.insert(entity.id)
            }
        }
        return SketchDirectTransformEdit(draft: draft, entityIDs: moved, source: source)
    }

    private func deformedCurve(_ entity: SketchEntity, offset: Point2) throws -> Curve {
        func move(_ point: Point2, _ role: SketchRef.Role) -> Point2 {
            let ref = SketchRef(entity.id, role)
            return point + Point2((axisGroups[0][ref] ?? 0) * offset.x, (axisGroups[1][ref] ?? 0) * offset.y)
        }
        switch entity.curve {
        case .point(let point): return .point(move(point, .point))
        case .line(let start, let end):
            let a = move(start, .start), b = move(end, .end)
            let result = Curve.line(a, b)
            guard result.isValid(in: source.coordinateSpace), simd_dot(end - start, b - a) > 0 else {
                throw SketchError.invalid("Deformation would collapse or reverse a line or move it outside the sketch coordinate limits.")
            }
            return result
        case .circle, .arc, .spline:
            throw SketchError.invalid("Deform supports only point-and-line sketches.")
        }
    }
}

public struct SketchDirectTransformEdit: Sendable {
    public let draft: SketchDraft
    public let entityIDs: Set<CADID>
    fileprivate let source: SketchDraft

    /// Validate the rebuilt sketch before accepting the drag. Every curve must match
    /// the requested placement, including the curves outside the moved group.
    public func validate(after solved: SketchDraft) throws {
        try Task.checkCancellation()
        let actual = SketchDirectGeometry(solved)
        guard actual.curves.count == draft.entities.count,
              solved.entities.count == draft.entities.count,
              draft.entities.allSatisfy({ entity in
                  actual.curves[entity.id].map { entity.curve.matchesDirectTransform($0) } == true
              }) else {
            throw SketchError.invalid("The solver would change geometry beyond the proposed movement. Edit the dimensions or constraints instead.")
        }
        try rejectNewContacts(from: SketchDirectGeometry(source), to: actual)
        if let before = try? SketchRegions.find(in: source).map(\.id) {
            guard let after = try? SketchRegions.find(in: solved).map(\.id), Set(before) == Set(after) else {
                try Task.checkCancellation()
                throw SketchError.invalid("The movement would change sketch profile topology. Keep the existing boundaries or repair the feature references.")
            }
        }
        try Task.checkCancellation()
    }

    private func rejectNewContacts(from before: SketchDirectGeometry, to after: SketchDirectGeometry) throws {
        for (ref, point) in after.points where ref.entityId.map(entityIDs.contains) == true {
            try Task.checkCancellation()
            guard let original = before.points[ref] else { continue }
            for other in after.points(near: point) {
                guard ref.entityId != other.reference.entityId, let previous = before.points[other.reference] else { continue }
                if simd_distance(original, previous) > SketchSolver.linearTolerance {
                    throw SketchError.invalid("The movement would coincide points that currently have separate positions.")
                }
            }
        }
        for (line, start, end) in after.lines {
            try Task.checkCancellation()
            guard case .line(let originalStart, let originalEnd)? = before.curves[line] else { continue }
            for point in after.points(on: start, end) where point.reference.entityId != line {
                guard entityIDs.contains(line) || point.reference.entityId.map(entityIDs.contains) == true,
                      let position = before.points[point.reference] else { continue }
                if !SketchDirectGeometry.isOnSegment(position, originalStart, originalEnd) {
                    throw SketchError.invalid("The movement would join a point to a separate line.")
                }
            }
        }
    }
}

public extension SketchDraft {
    /// Create a direct-manipulation plan against the accepted solved draft, using a current sketch handle.
    func planDirectTransform(_ kind: SketchDirectTransformKind, from anchor: SketchRef,
                             excludingProjected projected: Set<CADID> = []) throws -> SketchDirectTransformPlan {
        let geometry = SketchDirectGeometry(self)
        guard let id = anchor.entityId, let position = geometry.points[anchor] else {
            throw SketchError.invalid("Choose a current sketch point or curve handle.")
        }
        let linked = directTransformLinkedEntities
        switch kind {
        case .translate:
            let ids = try connectedTranslationGroup(from: id, geometry: geometry, fixedGeometry: projected.union(linked))
            return SketchDirectTransformPlan(anchorPosition: position, entityIDs: ids, kind: kind,
                                             source: self, axisGroups: [], lockedAxes: [])
        case .deform:
            guard !projected.contains(id), !linked.contains(id) else {
                throw SketchError.invalid("Choose an independent point to deform. Projected and linked geometry is fixed.")
            }
            let axes = try deformationAxes(from: anchor, geometry: geometry, fixedGeometry: projected.union(linked))
            let ids = Set(axes.groups.flatMap(\.keys).compactMap(\.entityId))
            return SketchDirectTransformPlan(anchorPosition: position, entityIDs: ids, kind: kind,
                                             source: self, axisGroups: axes.groups, lockedAxes: axes.locked)
        }
    }

    private var directTransformLinkedEntities: Set<CADID> {
        let sources = outlineOffsets.flatMap(\.sourceIDs) + sketchPatterns.flatMap(\.sourceIDs)
            + mirrorLinks.flatMap { $0.sourceIDs + [$0.axisID] }
        return linkedGeneratedEntities.union(sources)
    }

    private func connectedTranslationGroup(from anchor: CADID, geometry: SketchDirectGeometry,
                                           fixedGeometry: Set<CADID>) throws -> Set<CADID> {
        guard entities.count <= SketchRegions.maximumSourceCurves else {
            throw SketchError.invalid("Translate supports sketches with up to \(SketchRegions.maximumSourceCurves) entities. Split the sketch.")
        }
        var connections = SketchDirectComponents(geometry.curves.keys)
        var fixed = fixedGeometry
        for constraint in constraints {
            let ids = constraint.refs.compactMap(\.entityId)
            guard ids.allSatisfy({ geometry.curves[$0] != nil }) else {
                throw SketchError.invalid("Repair lost sketch constraint references before translating a group.")
            }
            connections.join(ids)
            if constraint.kind == .fixPoint || constraint.kind == .lockCurve || constraint.refs.contains(.origin) {
                fixed.formUnion(ids)
            }
        }
        for (reference, point) in geometry.points {
            try Task.checkCancellation()
            guard let id = reference.entityId else { continue }
            for other in geometry.points(near: point) {
                if let connected = other.reference.entityId { connections.join(id, connected) }
            }
        }
        for (id, start, end) in geometry.lines {
            try Task.checkCancellation()
            for point in geometry.points(on: start, end) {
                if let connected = point.reference.entityId { connections.join(id, connected) }
            }
        }
        let group = connections.group(containing: anchor)
        guard geometry.points.keys.filter({ $0.entityId.map(group.contains) == true }).count <= 80 else {
            throw SketchError.invalid("The connected group exceeds the 80-point translation limit. Split the sketch.")
        }
        guard fixed.isDisjoint(with: group) else {
            throw SketchError.invalid("This connected group includes fixed, projected, or linked geometry. Edit its constraints or make it independent before translating.")
        }
        return group
    }

    private func deformationAxes(from anchor: SketchRef, geometry: SketchDirectGeometry,
                                 fixedGeometry: Set<CADID>) throws -> (groups: [[SketchRef: Double]], locked: Set<Int>) {
        guard geometry.points.count <= 80 else {
            throw SketchError.invalid("Deform supports sketches with up to 80 points. Split the sketch.")
        }
        guard entities.allSatisfy({ $0.curve.kind == .line || $0.curve.kind == .point }) else {
            throw SketchError.invalid("Deform supports only point-and-line sketches. Use a dimension to edit curved geometry.")
        }
        let references = Set(geometry.points.keys).union([.origin])
        var axes = [SketchDeformationAxis(), SketchDeformationAxis()]
        var fixed = Set(geometry.points.keys.filter { $0.entityId.map(fixedGeometry.contains) == true }).union([.origin])
        var lineAxes: [CADID: Int] = [:]
        var lengths: [SketchConstraint] = []

        func lineEndpoints(_ constraint: SketchConstraint) throws -> (CADID, SketchRef, SketchRef) {
            guard let ref = constraint.refs.first, ref.role == .entity, let id = ref.entityId,
                  geometry.curves[id]?.kind == .line else {
                throw SketchError.invalid("The \(constraint.kind.title) constraint needs a current line before deforming.")
            }
            return (id, .init(id, .start), .init(id, .end))
        }

        // In imported and older sketches, adjacent endpoints can already share a
        // location without a Coincident constraint. Preserve those existing joins.
        for (reference, point) in geometry.points {
            for other in geometry.points(near: point) {
                axes[0].join(reference, other.reference)
                axes[1].join(reference, other.reference)
            }
        }

        for constraint in constraints {
            try Task.checkCancellation()
            switch constraint.kind {
            case .fixPoint:
                guard let point = constraint.refs.first else {
                    throw SketchError.invalid("Repair a lost Fix Point reference before deforming.")
                }
                if point.role == .entity {
                    // A line's Fix Point locks its midpoint. Opposite changes
                    // at the endpoints preserve that location on both axes.
                    let (_, a, b) = try lineEndpoints(constraint)
                    axes[0].join(a, b, multiplier: -1)
                    axes[1].join(a, b, multiplier: -1)
                } else if references.contains(point) {
                    fixed.insert(point)
                } else {
                    throw SketchError.invalid("Repair a lost Fix Point reference before deforming.")
                }
            case .lockCurve:
                let (_, a, b) = try lineEndpoints(constraint)
                fixed.formUnion([a, b])
            case .horizontal, .vertical:
                let (id, a, b) = try lineEndpoints(constraint)
                let direction = constraint.kind == .horizontal ? 0 : 1
                lineAxes[id] = direction
                axes[1 - direction].join(a, b)
            case .coincident, .horizontalAlignment, .verticalAlignment, .horizontalDistance, .verticalDistance:
                guard constraint.refs.count == 2, constraint.refs.allSatisfy(references.contains) else {
                    throw SketchError.invalid("Repair the \(constraint.kind.title) references before deforming.")
                }
                let targets = switch constraint.kind {
                case .horizontalDistance, .verticalAlignment: [0]
                case .verticalDistance, .horizontalAlignment: [1]
                default: [0, 1]
                }
                for axis in targets { axes[axis].join(constraint.refs[0], constraint.refs[1]) }
            case .length: lengths.append(constraint)
            default:
                throw SketchError.invalid("Deform cannot preserve the \(constraint.kind.title) constraint. Edit the dimension or use Translate.")
            }
        }
        for length in lengths {
            let (id, a, b) = try lineEndpoints(length)
            guard let direction = lineAxes[id] else {
                throw SketchError.invalid("Deform supports a Length dimension only on a line constrained Horizontal or Vertical.")
            }
            axes[direction].join(a, b)
        }
        let results = axes.map { $0.group(from: anchor, fixed: fixed) }
        return (results.map(\.weights), Set(results.indices.filter { results[$0].locked }))
    }
}

private struct SketchDirectGeometry {
    struct Handle {
        let reference: SketchRef
        let position: Point2
    }

    let curves: [CADID: Curve]
    let points: [SketchRef: Point2]
    let lines: [(CADID, Point2, Point2)]
    private let ordered: [Handle]

    init(_ draft: SketchDraft) {
        var curves: [CADID: Curve] = [:], points: [SketchRef: Point2] = [:], lines: [(CADID, Point2, Point2)] = []
        for entity in draft.entities {
            curves[entity.id] = entity.curve
            for role in entity.curve.directTransformRoles {
                points[SketchRef(entity.id, role)] = entity.curve.point(role)
            }
            if case .line(let start, let end) = entity.curve { lines.append((entity.id, start, end)) }
        }
        self.curves = curves; self.points = points; self.lines = lines
        ordered = points.map { Handle(reference: $0.key, position: $0.value) }.sorted { $0.position.x < $1.position.x }
    }

    func points(near target: Point2) -> [Handle] {
        let epsilon = SketchSolver.linearTolerance
        return points(between: target.x - epsilon, and: target.x + epsilon).filter {
            simd_distance($0.position, target) <= epsilon
        }
    }

    func points(on start: Point2, _ end: Point2) -> [Handle] {
        let epsilon = SketchSolver.linearTolerance
        let low = min(start.y, end.y) - epsilon, high = max(start.y, end.y) + epsilon
        return points(between: min(start.x, end.x) - epsilon, and: max(start.x, end.x) + epsilon).filter {
            (low...high).contains($0.position.y) && Self.isOnSegment($0.position, start, end)
        }
    }

    private func points(between low: Double, and high: Double) -> ArraySlice<Handle> {
        var left = 0, right = ordered.count
        while left < right {
            let middle = (left + right) / 2
            if ordered[middle].position.x < low { left = middle + 1 }
            else { right = middle }
        }
        let start = left
        right = ordered.count
        while left < right {
            let middle = (left + right) / 2
            if ordered[middle].position.x <= high { left = middle + 1 }
            else { right = middle }
        }
        return ordered[start..<left]
    }

    static func isOnSegment(_ point: Point2, _ start: Point2, _ end: Point2) -> Bool {
        let side = end - start, squaredLength = simd_length_squared(side)
        guard squaredLength > 0 else { return false }
        let t = simd_dot(point - start, side) / squaredLength
        let closest = start + min(1, max(0, t)) * side
        return simd_distance(closest, point) <= SketchSolver.linearTolerance
    }
}

private struct SketchDirectComponents<Key: Hashable> {
    private var parents: [Key: Key]

    init(_ keys: some Sequence<Key>) {
        parents = Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) })
    }

    private mutating func root(of key: Key) -> Key {
        var root = key
        while let parent = parents[root], parent != root { root = parent }
        var child = key
        while let parent = parents[child], parent != root {
            parents[child] = root
            child = parent
        }
        return root
    }

    mutating func join(_ first: Key, _ second: Key) {
        let a = root(of: first), b = root(of: second)
        if a != b { parents[b] = a }
    }

    mutating func join(_ keys: [Key]) {
        guard let first = keys.first else { return }
        for other in keys.dropFirst() { join(first, other) }
    }

    mutating func group(containing key: Key) -> Set<Key> {
        let target = root(of: key)
        return Set(Array(parents.keys).filter { root(of: $0) == target })
    }
}

private struct SketchDeformationAxis {
    private var neighbors: [SketchRef: [(reference: SketchRef, multiplier: Double)]] = [:]

    mutating func join(_ first: SketchRef, _ second: SketchRef, multiplier: Double = 1) {
        neighbors[first, default: []].append((second, multiplier))
        neighbors[second, default: []].append((first, multiplier))
    }

    func group(from anchor: SketchRef, fixed: Set<SketchRef>) -> (weights: [SketchRef: Double], locked: Bool) {
        var weights = [anchor: 1.0], pending = [anchor], locked = fixed.contains(anchor)
        while let current = pending.popLast(), let weight = weights[current] {
            for neighbor in neighbors[current, default: []] {
                let expected = weight * neighbor.multiplier
                if let previous = weights[neighbor.reference] {
                    // A point requiring opposite changes can only remain still.
                    if previous != expected { locked = true }
                } else {
                    weights[neighbor.reference] = expected
                    pending.append(neighbor.reference)
                    if fixed.contains(neighbor.reference) { locked = true }
                }
            }
        }
        return (weights, locked)
    }
}

private extension Curve {
    var directTransformRoles: [SketchRef.Role] {
        switch self {
        case .point: [.point]
        case .line: [.start, .end]
        case .circle: [.center]
        case .arc: [.center, .start, .end]
        case .spline: [.start, .control1, .control2, .end]
        }
    }

    func matchesDirectTransform(_ other: Self) -> Bool {
        guard kind == other.kind, directTransformRoles.allSatisfy({ role in
            guard let a = point(role), let b = other.point(role) else { return false }
            return simd_distance(a, b) <= SketchSolver.linearTolerance
        }) else { return false }
        if let radius, let otherRadius = other.radius, abs(radius - otherRadius) > SketchSolver.linearTolerance { return false }
        if case .arc(_, _, _, let sweep) = self, case .arc(_, _, _, let otherSweep) = other {
            return abs(sweep - otherSweep) <= SketchSolver.angularTolerance
        }
        return true
    }
}
