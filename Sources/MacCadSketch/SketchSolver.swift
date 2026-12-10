import Accelerate
import Foundation
import OSLog
import simd

public struct SketchSolution: Sendable {
    public enum Status: String, Sendable {
        case underconstrained = "Underconstrained"
        case fullyConstrained = "Fully constrained"
        case redundant = "Redundant constraints"
        case inconsistent = "Inconsistent constraints"
        case nonconvergent = "Solver did not converge"
        public var accepted: Bool { self == .underconstrained || self == .fullyConstrained }
    }
    public let status: Status
    public let sketch: SketchDraft
    public let linearResidual: Double
    public let angularResidual: Double
    public let degreesOfFreedom: Int?
}

public struct SketchSolver: Sendable {
    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    public static let linearTolerance = 0.00001
    public static let angularTolerance = 0.000001

    public struct Drag: Sendable {
        public let reference: SketchRef
        public let position: Point2
        public let cursorTolerance: Double?

        /// A pointer may land between feasible locations at the current zoom.
        /// Callers supplying exact model coordinates can omit the tolerance.
        public init(_ reference: SketchRef, to position: Point2, cursorTolerance: Double? = nil) {
            self.reference = reference
            self.position = position
            self.cursorTolerance = cursorTolerance.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
    }

    private let now: @Sendable () -> UInt64
    public init(now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.now = now
    }

    public func solve(_ draft: SketchDraft, drag: Drag? = nil) throws -> SketchSolution {
        let span = Self.performance.beginInterval("Sketch solve", id: Self.performance.makeSignpostID())
        defer { Self.performance.endInterval("Sketch solve", span) }
        try Task.checkCancellation()
        let started = now()
        let expired = { Task.isCancelled || self.now() &- started >= 1_000_000_000 }
        let result: SketchSolution
        if draft.outlineOffsets.isEmpty && !draft.hasLinkedSketchCopies {
            result = try solveDraft(draft, drag: drag, expired: expired)
        } else {
            try draft.validateOutlineOffsets()
            try draft.validateLinkedSketchCopies()
            if let entity = drag?.reference.entityId {
                if draft.linkedOutlineEntities.contains(entity) {
                    throw SketchError.invalid("Make the linked offset independent before dragging its curves.")
                }
                if draft.linkedPatternEntities.contains(entity) {
                    throw SketchError.invalid("Drag the pattern source curves or make the pattern independent.")
                }
                if draft.linkedMirrorEntities.contains(entity) {
                    throw SketchError.invalid("Drag the mirror’s source or axis, or make the mirrored copy independent.")
                }
            }
            let outlineDraft = draft.linkedSketchCopySourceDraft
            let authored = try solveDraft(outlineDraft.outlineSourceDraft, drag: drag, expired: expired)
            // Linked geometry follows the solved source without contributing free variables.
            var replayed = draft
            if authored.status.accepted {
                replayed = try outlineDraft.replayingOutlineOffsets(on: authored.sketch)
                if draft.hasLinkedSketchCopies {
                    replayed = try draft.replayingLinkedSketchCopies(on: replayed)
                }
            }
            let status: SketchSolution.Status = expired() ? .nonconvergent : authored.status
            result = SketchSolution(status: status, sketch: status.accepted ? replayed : draft,
                                    linearResidual: authored.linearResidual, angularResidual: authored.angularResidual,
                                    degreesOfFreedom: status.accepted ? authored.degreesOfFreedom : nil)
        }
        try Task.checkCancellation()
        return result
    }

    private func solveDraft(_ draft: SketchDraft, drag: Drag?, expired: () -> Bool) throws -> SketchSolution {
        guard draft.entities.allSatisfy({ $0.curve.isValid(in: draft.coordinateSpace) }),
              Set(draft.entities.map(\.id)).count == draft.entities.count,
              Set(draft.constraints.map(\.id)).count == draft.constraints.count else {
            throw SketchError.invalid("Invalid or duplicate sketch geometry.")
        }
        let components = try SketchComponent.partition(draft, drag: drag)
        if components.count == 1 {
            return try solveComponent(draft, drag: drag, expired: expired)
        }
        var proposed = draft
        var degreesOfFreedom = 0
        var linear = 0.0
        var angular = 0.0
        var failure: SketchSolution.Status?
        for component in components {
            if expired() {
                failure = .nonconvergent
                break
            }
            let input = SketchDraft(entities: component.indices.map { draft.entities[$0] },
                                    constraints: component.constraints, coordinateSpace: draft.coordinateSpace)
            let result = try solveComponent(input, drag: component.drag, expired: expired)
            linear = max(linear, result.linearResidual)
            angular = max(angular, result.angularResidual)
            guard let freedom = result.degreesOfFreedom else {
                failure = result.status
                if result.status != .redundant { break }
                continue
            }
            degreesOfFreedom += freedom
            for (index, entity) in zip(component.indices, result.sketch.entities) {
                proposed.entities[index] = entity
            }
        }
        return SketchSolution(status: failure ?? (degreesOfFreedom == 0 ? .fullyConstrained : .underconstrained),
                              sketch: failure == nil ? proposed : draft, linearResidual: linear, angularResidual: angular,
                              degreesOfFreedom: failure == nil ? degreesOfFreedom : nil)
    }

    private func solveComponent(_ draft: SketchDraft, drag: Drag?, expired: () -> Bool) throws -> SketchSolution {
        if expired() { return solution(.nonconvergent, draft, Residual()) }
        var system = Equations(draft)
        let initial = try system.seededVariables()
        let exactDrag = drag.map { Drag($0.reference, to: $0.position) }
        let exact = try solveBranches(system, from: initial, drag: exactDrag, expired: expired)
        guard canRetry(exact), let drag, drag.cursorTolerance != nil, !expired() else { return exact }
        return try solveBranches(system, from: initial, drag: drag, expired: expired)
    }

    private func solveBranches(_ equations: Equations, from initial: [Double], drag: Drag?,
                               expired: () -> Bool) throws -> SketchSolution {
        var system = equations
        let alignedSeed = try system.seededAlignedDimensions(from: initial, includeDiagonals: drag == nil)
        let linkageSeed = drag == nil ? system.seededDistanceLinkages(from: alignedSeed ?? initial) : nil
        let preferred = linkageSeed ?? alignedSeed
        var result = try solve(system, from: preferred ?? initial, drag: drag, expired: expired)
        if canRetry(result), preferred != nil, !expired() {
            result = try solve(system, from: initial, drag: drag, expired: expired)
        }
        if canRetry(result), linkageSeed != nil, !expired(),
           let mirrored = system.seededDistanceLinkages(from: alignedSeed ?? initial, mirrored: true) {
            result = try solve(system, from: mirrored, drag: drag, expired: expired)
        }
        var endpointSeed: [Double]?
        if canRetry(result), let drag, !expired() {
            var alternate = initial
            if system.seedDraggedPoint(drag, into: &alternate) {
                // Dragging directly across a center or anchor can leave the
                // linearization stationary. Try the requested side before giving up.
                endpointSeed = alternate
                result = try solve(system, from: alternate, drag: drag, expired: expired)
            }
        }
        if canRetry(result), !expired(), let joints = system.seededArcJoints(from: initial) {
            // The radius seed can leave an attached chord at its old size.
            // Retry with the line ends on the resized arc's previous branch.
            result = try solve(system, from: joints, drag: drag, expired: expired)
        }
        guard canRetry(result), system.hasLineTangency, !expired() else { return result }
        // Keep the previously solved side whenever it satisfies the edit. A
        // constrained point or a drag can require the other tangent branch.
        system.preservesLineTangencySide = false
        result = try solve(system, from: initial, drag: drag, expired: expired)
        guard canRetry(result), let endpointSeed, !expired() else { return result }
        return try solve(system, from: endpointSeed, drag: drag, expired: expired)
    }

    private func canRetry(_ result: SketchSolution) -> Bool {
        result.status == .inconsistent || result.status == .nonconvergent
    }

    private func solve(_ system: Equations, from initial: [Double], drag: Drag?, expired: () -> Bool) throws -> SketchSolution {
        let draft = system.draft
        var values = system.withLockedCurves(initial)
        var residual = try system.residual(values, drag: drag)
        var damping = 1e-8
        var lastStep: (factor: Factorization, maximum: Double)?
        for _ in 0..<60 {
            if expired() { return solution(.nonconvergent, draft, residual) }
            if residual.accepted {
                var hard = try system.residual(values, drag: nil)
                var sketch = system.unpack(values)
                if let lastStep {
                    // Reuse the last linearization for one small correction.
                    // This limits accumulated joint error on long connected profiles.
                    let nearby = residual.nearbyDrag != nil
                    let target = nearby ? hard.scaled + [0, 0] : residual.scaled
                    let correction = lastStep.factor.step(target, damping: 1e-12)
                    if correction.allSatisfy({ abs($0) <= lastStep.maximum }) {
                        let candidate = system.withLockedCurves(zip(values, correction).map(+))
                        if let trial = try? system.residual(candidate, drag: drag), trial.accepted,
                           let candidateHard = try? system.residual(candidate, drag: nil),
                           nearby ? candidateHard.norm < hard.norm : trial.norm < residual.norm {
                            let refined = system.unpack(candidate)
                            if refined.entities.allSatisfy({ $0.curve.isValid(in: refined.coordinateSpace) }) {
                                values = candidate
                                hard = candidateHard
                                sketch = refined
                            }
                        }
                    }
                }
                // Restore exact dimensions and clean up numerical overshoot
                // at the coordinate bounds when the constraints still hold.
                let bounded = system.withSolvedLimits(values)
                if bounded != values, let trial = try? system.residual(bounded, drag: drag), trial.accepted {
                    let refined = system.unpack(bounded)
                    if refined.entities.allSatisfy({ $0.curve.isValid(in: draft.coordinateSpace) }) {
                        values = bounded
                        hard = drag == nil ? trial : try system.residual(bounded, drag: nil)
                        sketch = refined
                    }
                }
                let decomposition = try factor(system, values, hard, drag: nil, forRank: true, expired: expired)
                if expired() { return solution(.nonconvergent, draft, hard) }
                guard let decomposition else { return solution(.nonconvergent, draft, hard) }
                guard sketch.entities.allSatisfy({ $0.curve.isValid(in: sketch.coordinateSpace) }) else {
                    return solution(.inconsistent, draft, residual)
                }
                let rank = decomposition.rank
                if rank < hard.values.count { return solution(.redundant, draft, hard) }
                let degreesOfFreedom = values.count - rank
                return solution(degreesOfFreedom == 0 ? .fullyConstrained : .underconstrained, sketch, hard,
                                degreesOfFreedom: degreesOfFreedom)
            }
            guard let decomposition = try factor(system, values, residual, drag: drag, expired: expired) else {
                return solution(.nonconvergent, draft, residual)
            }
            let step = decomposition.step(residual.scaled, damping: damping)
            let candidate = system.withLockedCurves(zip(values, step).map(+))
            guard candidate.allSatisfy(\.isFinite) else { return solution(.nonconvergent, draft, residual) }
            if let trial = try? system.residual(candidate, drag: drag), trial.norm < residual.norm {
                values = candidate
                residual = trial
                damping = max(1e-12, damping * 0.3)
                if trial.accepted {
                    lastStep = (decomposition, step.reduce(0) { max($0, abs($1)) })
                }
            } else {
                damping *= 10
                if damping > 1e8 { return solution(.inconsistent, draft, residual) }
            }
            if !residual.accepted && step.allSatisfy({ abs($0) < 1e-13 }) {
                return solution(.inconsistent, draft, residual)
            }
        }
        return solution(.nonconvergent, draft, residual)
    }

    private func solution(_ status: SketchSolution.Status, _ draft: SketchDraft, _ residual: Residual,
                          degreesOfFreedom: Int? = nil) -> SketchSolution {
        SketchSolution(status: status, sketch: draft, linearResidual: residual.linear, angularResidual: residual.angular,
                       degreesOfFreedom: degreesOfFreedom)
    }

    private func factor(_ system: Equations, _ values: [Double], _ residual: Residual,
                        drag: Drag?, forRank: Bool = false, expired: () -> Bool) throws -> Factorization? {
        let rows = residual.values.count
        guard rows > 0, !values.isEmpty else { return Factorization(rows: rows, columns: values.count, matrix: []) }
        let dependencies = system.variableRows(in: residual, drag: drag, includingLockedCurves: forRank)
        var usedGroups = Array(repeating: Set<Int>(), count: rows)
        var groups: [[Int]] = []
        var groupByVariable = Array(repeating: 0, count: values.count)
        for (column, affected) in dependencies.enumerated() where !affected.isEmpty {
            if expired() { return nil }
            // Perturb columns together only when no constraint row depends on both.
            let used = affected.reduce(into: Set<Int>()) { $0.formUnion(usedGroups[$1]) }
            let group = groups.indices.first { !used.contains($0) } ?? groups.count
            if group == groups.count { groups.append([]) }
            groups[group].append(column)
            groupByVariable[column] = group
            for row in affected { usedGroups[row].insert(group) }
        }
        let steps = values.indices.map {
            max(system.steps[$0], 32 * Double.ulpOfOne * max(1, abs(values[$0])))
        }
        var differences: [[Double]] = []
        for columns in groups {
            if expired() { return nil }
            var plus = values, minus = values
            for column in columns {
                plus[column] += steps[column]
                minus[column] -= steps[column]
            }
            let upper = try system.residual(plus, drag: drag).scaled
            let lower = try system.residual(minus, drag: drag).scaled
            differences.append(upper.indices.map { row in
                let difference = upper[row] - lower[row]
                return residual.angles[row]?.period.map { difference.remainder(dividingBy: $0) } ?? difference
            })
        }

        var matrix: [Double] = []
        var rowMaximum = Array(repeating: 0.0, count: rows)
        let diagonalRows = forRank ? system.diagonalRankRows(values, residual: residual) : [:]
        for index in values.indices {
            if expired() { return nil }
            var column = Array(repeating: 0.0, count: rows)
            for row in dependencies[index] {
                let value = diagonalRows[row].map { $0[index, default: 0] }
                    ?? differences[groupByVariable[index]][row] / (2 * steps[index])
                column[row] = value
                if forRank { rowMaximum[row] = max(rowMaximum[row], abs(value)) }
            }
            matrix.append(contentsOf: column)
        }
        if forRank {
            // Normalize sensitivity for rank classification only. The optimization
            // step still uses the original Jacobian and its matching residual weights.
            for column in values.indices {
                let start = column * rows
                let affected = dependencies[column]
                for row in affected where rowMaximum[row] > 1e-12 { matrix[start + row] /= rowMaximum[row] }
                let maximum = affected.reduce(0.0) { max($0, abs(matrix[start + $1])) }
                if maximum > 1e-12 {
                    for row in affected { matrix[start + row] /= maximum }
                }
            }
        }
        guard !expired() else { return nil }
        return Factorization(rows: rows, columns: values.count, matrix: matrix, vectors: !forRank, expired: expired)
    }
}

private struct SketchComponent {
    var indices: [Int] = []
    var constraints: [SketchConstraint] = []
    var drag: SketchSolver.Drag?

    static func partition(_ draft: SketchDraft, drag: SketchSolver.Drag?) throws -> [Self] {
        let indices = Dictionary(uniqueKeysWithValues: draft.entities.enumerated().map { ($0.element.id, $0.offset) })
        var parent = Array(draft.entities.indices)
        func group(_ index: Int) -> Int {
            var root = index
            while parent[root] != root {
                parent[root] = parent[parent[root]]
                root = parent[root]
            }
            return root
        }
        func entityIndex(_ ref: SketchRef) throws -> Int? {
            if ref == .origin { return nil }
            guard let id = ref.entityId, let index = indices[id] else {
                throw SketchError.invalid("Select geometry compatible with the constraint.")
            }
            return index
        }

        // The origin is a constant. Two relations using it do not couple their entities.
        let constraintOwners = try draft.constraints.map { constraint -> Int? in
            try Task.checkCancellation()
            let members = try constraint.refs.compactMap(entityIndex)
            guard let owner = members.first else { return nil }
            for member in members.dropFirst() {
                let first = group(owner), second = group(member)
                parent[max(first, second)] = min(first, second)
            }
            return owner
        }
        let constantGroup = draft.entities.count
        var components: [Int: Self] = [:]
        for index in draft.entities.indices {
            try Task.checkCancellation()
            components[group(index), default: Self()].indices.append(index)
        }
        for (owner, constraint) in zip(constraintOwners, draft.constraints) {
            components[owner.map(group) ?? constantGroup, default: Self()].constraints.append(constraint)
        }
        if let drag {
            let owner = try entityIndex(drag.reference).map(group) ?? constantGroup
            components[owner, default: Self()].drag = drag
        }
        return components.sorted { $0.key < $1.key }.map(\.value)
    }
}

private struct Residual {
    enum Angle {
        case periodic(Double)
        case signed

        var period: Double? {
            if case .periodic(let value) = self { return value }
            return nil
        }
    }

    var values: [Double] = []
    var scales: [Double] = []
    var angles: [Angle?] = []
    var constraintRows: [Range<Int>] = []
    var internalTangencySatisfied = true
    var nearbyDrag: (delta: Point2, tolerance: Double)?
    var scaled: [Double] { zip(values, scales).map(/) }
    var norm: Double { scaled.reduce(0) { $0 + $1 * $1 } }
    var linear: Double { maximum(angle: false) }
    var angular: Double { maximum(angle: true) }
    var accepted: Bool {
        internalTangencySatisfied && linear <= SketchSolver.linearTolerance && angular <= SketchSolver.angularTolerance
            && (nearbyDrag.map { simd_length($0.delta) <= $0.tolerance } ?? true)
    }

    mutating func add(_ value: Double, scale: Double, angle: Angle? = nil) {
        values.append(value)
        scales.append(scale)
        angles.append(angle)
    }

    private func maximum(angle: Bool) -> Double {
        let constraintValueCount = nearbyDrag == nil ? values.count : values.count - 2
        return zip(values.prefix(constraintValueCount), angles).lazy.filter { ($0.1 != nil) == angle }
            .map { abs($0.0) }.max() ?? 0
    }
}

private struct Equations {
    let draft: SketchDraft
    let scale: Double
    let variables: [Double]
    let steps: [Double]
    let positions: [CADID: Int]
    let offsets: [Int]
    private let drivenRadii: [CADID: Double]
    private let tangentRadii: [CADID: Double]
    private let equalRadiusNeighbors: [CADID: [CADID]]
    private let lockedCurves: Set<CADID>
    private var freeDiagonalAxes: [Int: Int] = [:]
    private var alternateEnclosures: [CADID: Bool] = [:]
    var preservesLineTangencySide = true

    var hasLineTangency: Bool {
        draft.constraints.contains { constraint in
            constraint.kind == .tangent && constraint.refs.contains { ref in
                guard let index = ref.entityId.flatMap({ positions[$0] }) else { return false }
                return draft.entities[index].curve.kind == .line
            }
        }
    }

    init(_ draft: SketchDraft) {
        self.draft = draft
        let coordinates = draft.entities.flatMap { entity -> [Point2] in
            if case .spline(let a, let b, let c, let d) = entity.curve { return [a, b, c, d] }
            return entity.curve.points
        }
        if let head = coordinates.first {
            let low = coordinates.reduce(head, simd_min)
            let high = coordinates.reduce(head, simd_max)
            scale = max(1, simd_length(high - low))
        } else {
            scale = 1
        }
        var data: [Double] = []
        var steps: [Double] = []
        var offsets: [Int] = []
        var positions: [CADID: Int] = [:]
        for (index, entity) in draft.entities.enumerated() {
            positions[entity.id] = index
            offsets.append(data.count)
            switch entity.curve {
            case .line(let a, let b):
                data += [a.x / scale, a.y / scale, b.x / scale, b.y / scale]
                steps += Array(repeating: min(1e-7, simd_distance(a, b) / scale * 1e-4), count: 4)
            case .circle(let c, let r):
                data += [c.x / scale, c.y / scale, r / scale]
                steps += Array(repeating: min(1e-7, r / scale * 1e-4), count: 3)
            case .arc(let c, let r, let t, let sweep):
                data += [c.x / scale, c.y / scale, r / scale, t, sweep]
                steps += Array(repeating: min(1e-7, r / scale * 1e-4), count: 3) + [1e-7, min(1e-7, abs(sweep) / 4)]
            case .spline(let a, let b, let c, let d):
                for point in [a, b, c, d] {
                    data += [point.x / scale, point.y / scale]
                }
                steps += Array(repeating: min(1e-7, simd_distance(a, d) / scale * 1e-4), count: 8)
            }
        }
        variables = data
        self.steps = steps
        self.positions = positions
        self.offsets = offsets
        let sourceLocks = Set(draft.constraints.compactMap { constraint -> CADID? in
            guard constraint.kind == .lockCurve, constraint.refs.first?.role == .entity else { return nil }
            return constraint.refs.first?.entityId
        })
        lockedCurves = sourceLocks
        let lockedRadii = sourceLocks.reduce(into: [CADID: Double]()) { radii, id in
            if let index = positions[id], let radius = draft.entities[index].curve.radius { radii[id] = radius }
        }
        (drivenRadii, equalRadiusNeighbors) = Self.radiusConstraints(in: draft, lockedRadii: lockedRadii)
        tangentRadii = Self.tangencyRadii(in: draft, driven: drivenRadii)
    }

    private static func radiusConstraints(in draft: SketchDraft, lockedRadii: [CADID: Double])
        -> ([CADID: Double], [CADID: [CADID]]) {
        var radii = lockedRadii
        var equal: [CADID: [CADID]] = [:]
        for constraint in draft.constraints {
            switch constraint.kind {
            case .radius:
                guard let first = constraint.refs.first?.entityId, case .scalar(let value) = constraint.value,
                      lockedRadii[first] == nil, Curve.supportedRadiusRange.contains(value) else { continue }
                radii[first] = value
            case .equalRadius:
                guard constraint.refs.count == 2, let first = constraint.refs[0].entityId,
                      let second = constraint.refs[1].entityId else { continue }
                equal[first, default: []].append(second)
                equal[second, default: []].append(first)
            default: break
            }
        }
        // Carry a driving radius through equal-radius relations.
        var queue = draft.entities.map(\.id).filter { radii[$0] != nil }
        var next = 0
        while next < queue.count {
            let id = queue[next]
            next += 1
            for neighbor in equal[id] ?? [] where radii[neighbor] == nil {
                radii[neighbor] = radii[id]
                queue.append(neighbor)
            }
        }
        return (radii, equal)
    }

    private static func tangencyRadii(in draft: SketchDraft, driven: [CADID: Double]) -> [CADID: Double] {
        guard draft.constraints.contains(where: { $0.kind == .tangentInside }) else { return driven }
        var anchors: [SketchRef: Point2] = [:]
        for constraint in draft.constraints {
            switch (constraint.kind, constraint.refs.count) {
            case (.fixPoint, 1):
                if case .point(let position) = constraint.value { anchors[constraint.refs[0]] = position }
            case (.coincident, 2), (.concentric, 2):
                guard constraint.refs.contains(.origin), let reference = constraint.refs.first(where: { $0 != .origin }),
                      let id = reference.entityId else { continue }
                let point = constraint.kind == .concentric ? SketchRef(id, .center) : reference
                anchors[point] = .zero
            default:
                break
            }
        }
        var result = driven
        for entity in draft.entities where entity.curve.kind == .arc && result[entity.id] == nil {
            let id = entity.id
            guard let center = anchors[SketchRef(id, .center)],
                  let endpoint = anchors[SketchRef(id, .start)] ?? anchors[SketchRef(id, .end)] else { continue }
            let radius = simd_distance(center, endpoint)
            if Curve.supportedRadiusRange.contains(radius) { result[id] = radius }
        }
        return result
    }

    private func knownTangentRadii(_ first: SketchRef, _ second: SketchRef) -> (Double, Double)? {
        guard let firstID = first.entityId, let secondID = second.entityId,
              let a = tangentRadii[firstID], let b = tangentRadii[secondID] else { return nil }
        return (a, b)
    }

    func withDrivenRadii(_ values: [Double]) -> [Double] {
        var result = values
        for (id, radius) in drivenRadii {
            guard let index = positions[id], draft.entities[index].curve.radius != nil else { continue }
            let offset = offsets[index] + 2
            let scaled = radius / scale
            if result[offset] != scaled { result[offset] = scaled }
        }
        return result
    }

    func withSolvedLimits(_ values: [Double]) -> [Double] {
        var result = withDrivenRadii(values)
        let limit = draft.coordinateSpace.coordinateLimit / scale
        let tolerance = SketchSolver.linearTolerance / scale
        for index in draft.entities.indices {
            let start = offsets[index]
            let count = switch draft.entities[index].curve.kind {
            case .line: 4
            case .circle, .arc: 2
            case .spline: 8
            }
            for offset in start..<(start + count) {
                let excess = abs(result[offset]) - limit
                if excess > 0 && excess <= tolerance {
                    result[offset] = result[offset].sign == .minus ? -limit : limit
                }
            }
        }
        return withLockedCurves(result)
    }

    private func variableRange(for entity: Int) -> Range<Int> {
        offsets[entity]..<(entity + 1 < offsets.count ? offsets[entity + 1] : variables.count)
    }

    func withLockedCurves(_ values: [Double]) -> [Double] {
        guard !lockedCurves.isEmpty else { return values }
        var result = values
        for id in lockedCurves {
            guard let entity = positions[id] else { continue }
            let range = variableRange(for: entity)
            if !result[range].elementsEqual(variables[range]) {
                result.replaceSubrange(range, with: variables[range])
            }
        }
        return result
    }

    private var lockedPoints: [SketchRef: Point2] {
        var points: [SketchRef: Point2] = [:]
        for id in lockedCurves {
            guard let index = positions[id] else { continue }
            for role in [SketchRef.Role.center, .start, .end, .control1, .control2] {
                if let point = draft.entities[index].curve.point(role) { points[SketchRef(id, role)] = point }
            }
        }
        return points
    }

    func seededArcJoints(from values: [Double]) -> [Double]? {
        guard !drivenRadii.isEmpty else { return nil }
        let seeded = unpack(values)
        var result = values
        func moveLineEnd(_ line: SketchRef, to arc: SketchRef) {
            guard arc.role == .start || arc.role == .end,
                  let arcID = arc.entityId, let arcIndex = positions[arcID],
                  case .arc(_, let prior, _, _) = draft.entities[arcIndex].curve,
                  let driven = drivenRadii[arcID], driven != prior,
                  let point = seeded.entities[arcIndex].curve.point(arc.role) else { return }
            seedLineEndpoint(line, at: point, into: &result)
        }
        for constraint in draft.constraints where constraint.kind == .coincident && constraint.refs.count == 2 {
            moveLineEnd(constraint.refs[0], to: constraint.refs[1])
            moveLineEnd(constraint.refs[1], to: constraint.refs[0])
        }
        return result == values ? nil : result
    }

    func seededDistanceLinkages(from values: [Double], mirrored: Bool = false) -> [Double]? {
        let distances = draft.constraints.filter { $0.kind == .distance && $0.refs.count == 2 }
        guard !distances.isEmpty else { return nil }
        var anchors = lockedPoints
        anchors[.origin] = .zero
        var lengths: [CADID: Double] = [:]
        var axes: [CADID: Int] = [:]
        var neighbors: [SketchRef: [SketchRef]] = [:]
        func link(_ first: SketchRef, _ second: SketchRef) {
            neighbors[first, default: []].append(second)
            neighbors[second, default: []].append(first)
        }
        for constraint in draft.constraints {
            switch (constraint.kind, constraint.refs.count) {
            case (.coincident, 2):
                link(constraint.refs[0], constraint.refs[1])
            case (.fixPoint, 1):
                guard case .point(let position) = constraint.value else { continue }
                let reference = constraint.refs[0]
                anchors[reference] = position
                if position == .zero { link(reference, .origin) }
            case (.length, 1):
                if let id = constraint.refs[0].entityId, case .scalar(let length) = constraint.value,
                   SketchConstraint.linearDimensionRange.contains(length) { lengths[id] = length }
            case (.horizontal, 1), (.vertical, 1):
                if let id = constraint.refs[0].entityId { axes[id] = constraint.kind == .horizontal ? 0 : 1 }
            default:
                break
            }
        }
        guard lengths.count >= 2, !axes.isEmpty else { return nil }

        func group(of reference: SketchRef) -> Set<SketchRef> {
            var reached: Set<SketchRef> = [reference]
            var pending = [reference]
            while let next = pending.popLast() {
                pending.append(contentsOf: (neighbors[next] ?? []).filter { reached.insert($0).inserted })
            }
            return reached
        }
        func lineEnds(in group: Set<SketchRef>) -> [SketchRef] {
            group.compactMap { reference in lineEndpointOffset(reference).map { (reference, $0) } }
                .sorted { $0.1 < $1.1 }.map(\.0)
        }

        var result = values
        for constraint in distances {
            guard case .scalar(let target) = constraint.value,
                  SketchConstraint.linearDimensionRange.contains(target) else { continue }
            let first = constraint.refs[0], second = constraint.refs[1]
            for (pin, tip) in [(first, second), (second, first)] {
                let pinned = group(of: pin), moving = group(of: tip)
                let fixed = Set(pinned.compactMap { anchors[$0] })
                guard fixed.count == 1, let anchor = fixed.first, !moving.contains(where: { anchors[$0] != nil }),
                      let priorTip = draft.point(tip),
                      abs(simd_distance(anchor, priorTip) - target) > 8 * max(target.ulp, anchor.x.ulp, anchor.y.ulp)
                else { continue }
                let tipEnds = lineEnds(in: moving)
                for base in lineEnds(in: pinned) {
                    guard let id = base.entityId, let a = lengths[id], let axis = axes[id] else { continue }
                    let baseJoint = SketchRef(id, base.role == .start ? .end : .start)
                    guard let priorJoint = draft.point(baseJoint) else { continue }
                    let joined = group(of: baseJoint)
                    for arm in tipEnds {
                        guard let armID = arm.entityId, armID != id, let b = lengths[armID],
                              joined.contains(SketchRef(armID, arm.role == .start ? .end : .start)),
                              target > abs(a - b), target < a + b else { continue }
                        var direction = Point2.zero
                        direction[axis] = priorJoint[axis] < anchor[axis] ? -1 : 1
                        let normal = Point2(-direction.y, direction.x)
                        let axial = ((target - b) * (target + b) + a * a) / (2 * a)
                        let height = sqrt(max(0, (target - axial) * (target + axial)))
                        // The two link lengths and the new distance form a
                        // triangle. Keep its previous side of the fixed leg.
                        let priorSide = simd_dot(priorTip - anchor, normal) < 0 ? -1.0 : 1.0
                        let side = mirrored ? -priorSide : priorSide
                        let joint = anchor + a * direction
                        let destination = anchor + axial * direction + side * height * normal
                        guard draft.coordinateSpace.contains(joint), draft.coordinateSpace.contains(destination) else { continue }
                        for (refs, point) in [(pinned, anchor), (joined, joint), (moving, destination)] {
                            for reference in refs { seedLineEndpoint(reference, at: point, into: &result) }
                        }
                    }
                }
            }
        }
        return result == values ? nil : result
    }

    private func seedLineEndpoint(_ reference: SketchRef, at point: Point2, into values: inout [Double]) {
        guard let offset = lineEndpointOffset(reference), draft.coordinateSpace.contains(point) else { return }
        values[offset] = point.x / scale
        values[offset + 1] = point.y / scale
    }

    private func lineEndpointOffset(_ reference: SketchRef) -> Int? {
        guard reference.role == .start || reference.role == .end,
              let id = reference.entityId, let index = positions[id], draft.entities[index].curve.kind == .line
        else { return nil }
        return offsets[index] + (reference.role == .end ? 2 : 0)
    }

    mutating func seededAlignedDimensions(from values: [Double], includeDiagonals: Bool) throws -> [Double]? {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        let dimensions = draft.constraints.filter { $0.kind == .length && $0.value == .scalar(minimum) }
        let diagonals = includeDiagonals ? draft.constraints.indices.filter {
            draft.constraints[$0].kind == .distance && draft.constraints[$0].refs.count == 2
        } : []
        guard !dimensions.isEmpty || !diagonals.isEmpty else { return nil }
        var alignments: [CADID: Int] = [:]
        var lengths: [CADID: Double] = [:]
        var fixedPoints = lockedPoints
        fixedPoints[.origin] = .zero
        var links: [[SketchRef: [SketchRef]]] = [[:], [:]]
        func link(_ first: SketchRef, _ second: SketchRef, on axis: Int) {
            links[axis][first, default: []].append(second)
            links[axis][second, default: []].append(first)
        }
        for constraint in draft.constraints {
            switch (constraint.kind, constraint.refs.count) {
            case (.coincident, 2):
                for axis in 0..<2 { link(constraint.refs[0], constraint.refs[1], on: axis) }
            case (.horizontalAlignment, 2), (.verticalAlignment, 2):
                let coordinate = constraint.kind == .horizontalAlignment ? 1 : 0
                link(constraint.refs[0], constraint.refs[1], on: coordinate)
            case (.horizontal, 1), (.vertical, 1):
                guard let id = constraint.refs[0].entityId else { continue }
                let axis = constraint.kind == .horizontal ? 0 : 1
                alignments[id] = axis
                link(SketchRef(id, .start), SketchRef(id, .end), on: 1 - axis)
            case (.length, 1):
                if let id = constraint.refs[0].entityId, case .scalar(let length) = constraint.value,
                   SketchConstraint.linearDimensionRange.contains(length) { lengths[id] = length }
            case (.fixPoint, 1):
                if case .point(let position) = constraint.value {
                    fixedPoints[constraint.refs[0]] = position
                    if position == .zero {
                        for axis in 0..<2 { link(constraint.refs[0], .origin, on: axis) }
                    }
                }
            default:
                break
            }
        }

        func group(of endpoint: SketchRef, on axis: Int) -> Set<SketchRef> {
            var reached: Set<SketchRef> = [endpoint]
            var remaining = [endpoint]
            while let next = remaining.popLast() {
                remaining.append(contentsOf: (links[axis][next] ?? []).filter { reached.insert($0).inserted })
            }
            return reached
        }

        var seeded = values
        func placeSide(_ group: Set<SketchRef>, at coordinate: Double, on axis: Int) {
            for endpoint in group {
                if let offset = lineEndpointOffset(endpoint) { seeded[offset + axis] = coordinate }
            }
        }

        func seedSide(from pinned: Set<SketchRef>, to moving: Set<SketchRef>, axis: Int,
                      anchor: Double, displacement: Double) {
            let pinnedCoordinate = anchor / scale
            let storedAnchor = pinnedCoordinate * scale
            var coordinate = (storedAnchor + displacement) / scale
            if abs(coordinate * scale - storedAnchor) < minimum {
                coordinate = displacement > 0 ? coordinate.nextUp : coordinate.nextDown
            }
            guard abs(coordinate * scale) <= draft.coordinateSpace.coordinateLimit else { return }
            // Move the whole joined side together. A Newton step from the old
            // width can otherwise leave one of the edges just below the limit.
            placeSide(pinned, at: pinnedCoordinate, on: axis)
            placeSide(moving, at: coordinate, on: axis)
        }

        for dimension in dimensions {
            guard let id = dimension.refs.first?.entityId, let index = positions[id], let axis = alignments[id],
                  case .line(let a, let b) = draft.entities[index].curve else { continue }
            let delta = b[axis] - a[axis]
            let roundoff = 2 * max(a[axis].ulp, b[axis].ulp)
            guard abs(abs(delta) - minimum) > roundoff else { continue }
            let starts = group(of: SketchRef(id, .start), on: axis)
            let ends = group(of: SketchRef(id, .end), on: axis)
            let fixedStart = starts.compactMap { fixedPoints[$0]?[axis] }.min()
            let fixedEnd = ends.compactMap { fixedPoints[$0]?[axis] }.min()
            let width = delta.sign == .minus ? -minimum : minimum
            let pinned: Set<SketchRef>, moving: Set<SketchRef>, anchor: Double, displacement: Double
            switch (fixedStart, fixedEnd) {
            case (let value?, nil): (pinned, moving, anchor, displacement) = (starts, ends, value, width)
            case (nil, let value?): (pinned, moving, anchor, displacement) = (ends, starts, value, -width)
            default: continue
            }
            seedSide(from: pinned, to: moving, axis: axis, anchor: anchor, displacement: displacement)
        }

        func alignedSides(from first: Set<SketchRef>, to second: Set<SketchRef>, axis: Int) -> Set<CADID> {
            Set(first.compactMap { reference in
                guard let id = reference.entityId, lineEndpointOffset(reference) != nil, alignments[id] == axis,
                      second.contains(SketchRef(id, reference.role == .start ? .end : .start)) else { return nil }
                return id
            })
        }

        if includeDiagonals, !dimensions.isEmpty {
            // An anchored diagonal midpoint fixes both axes of a centered box.
            // Seed both projections together when either span is at the minimum
            // so numerical residuals cannot put its opposite sides below that limit.
            for constraint in draft.constraints {
                let diagonal: SketchRef
                let fixed: SketchRef
                switch (constraint.kind, constraint.refs.count) {
                case (.fixPoint, 1):
                    diagonal = constraint.refs[0]
                    fixed = diagonal
                case (.midpoint, 2):
                    diagonal = constraint.refs[1]
                    fixed = constraint.refs[0]
                default:
                    continue
                }
                guard diagonal.role == .entity, let center = fixedPoints[fixed], let id = diagonal.entityId,
                      let index = positions[id], case .line(let a, let b) = draft.entities[index].curve else { continue }
                let starts = (0..<2).map { group(of: SketchRef(id, .start), on: $0) }
                let ends = (0..<2).map { group(of: SketchRef(id, .end), on: $0) }
                let spans = (0..<2).compactMap { axis -> Double? in
                    guard starts[axis].isDisjoint(with: ends[axis]),
                          starts[axis].union(ends[axis]).allSatisfy({ fixedPoints[$0] == nil }) else { return nil }
                    let magnitudes = Set(alignedSides(from: starts[axis], to: ends[axis], axis: axis).compactMap { lengths[$0] })
                    guard magnitudes.count == 1, let magnitude = magnitudes.first else { return nil }
                    return b[axis] < a[axis] ? -magnitude : magnitude
                }
                guard spans.count == 2, spans.contains(where: { abs($0) == minimum }) else { continue }
                for axis in 0..<2 {
                    let halfSpan = spans[axis] / 2
                    let start = (center[axis] - halfSpan) / scale
                    var end = (center[axis] + halfSpan) / scale
                    if abs(end * scale - start * scale) < minimum {
                        end = halfSpan > 0 ? end.nextUp : end.nextDown
                    }
                    let limit = draft.coordinateSpace.coordinateLimit
                    guard abs(start * scale) <= limit, abs(end * scale) <= limit else { continue }
                    placeSide(starts[axis], at: start, on: axis)
                    placeSide(ends[axis], at: end, on: axis)
                }
            }
        }

        for index in diagonals {
            let diagonal = draft.constraints[index]
            guard case .scalar(let distance) = diagonal.value,
                  SketchConstraint.linearDimensionRange.contains(distance) else { continue }
            for (first, second) in [(diagonal.refs[0], diagonal.refs[1]), (diagonal.refs[1], diagonal.refs[0])] {
                let starts = (0..<2).map { group(of: first, on: $0) }
                let ends = (0..<2).map { group(of: second, on: $0) }
                let anchors = (0..<2).compactMap { axis in starts[axis].compactMap { fixedPoints[$0]?[axis] }.min() }
                guard anchors.count == 2, ends.allSatisfy({ $0.allSatisfy { fixedPoints[$0] == nil } }),
                      let a = draft.point(first), let b = draft.point(second) else { continue }
                let sides = (0..<2).map { alignedSides(from: starts[$0], to: ends[$0], axis: $0) }
                guard sides.allSatisfy({ !$0.isEmpty }) else { continue }
                let driven = sides.enumerated().flatMap { axis, ids in ids.compactMap { lengths[$0].map { (axis, $0) } } }
                guard driven.count == 1, let (knownAxis, known) = driven.first else { continue }
                guard distance >= hypot(known, minimum) else {
                    throw SketchError.invalid("This point distance would make an aligned side shorter than 0.001 mm.")
                }
                freeDiagonalAxes[index] = 1 - knownAxis
                let unknown = max(minimum, sqrt((distance - known) * (distance + known)))
                // Near the known side length a small diagonal residual can
                // hide a large width error. Seed both exact projections.
                for axis in 0..<2 {
                    let magnitude = axis == knownAxis ? known : unknown
                    let sign = b[axis] < a[axis] ? -1.0 : 1.0
                    seedSide(from: starts[axis], to: ends[axis], axis: axis, anchor: anchors[axis],
                             displacement: sign * magnitude)
                }
            }
        }
        return seeded == values ? nil : seeded
    }

    func diagonalRankRows(_ values: [Double], residual: Residual) -> [Int: [Int: Double]] {
        var rows: [Int: [Int: Double]] = [:]
        for (index, axis) in freeDiagonalAxes {
            let refs = draft.constraints[index].refs
            let columns = refs.map { lineEndpointOffset($0).map { $0 + axis } }
            guard zip(refs, columns).allSatisfy({ $0.0 == .origin || $0.1 != nil }) else { continue }
            let delta = (columns[1].map { values[$0] } ?? 0) - (columns[0].map { values[$0] } ?? 0)
            var row: [Int: Double] = [:]
            if delta != 0 {
                // The aligned sides already fix the other projection. Remove
                // its derivative before scaling this row for rank detection.
                let sign = delta < 0 ? -1.0 : 1.0
                if let first = columns[0] { row[first] = -sign }
                if let second = columns[1] { row[second, default: 0] += sign }
            }
            rows[residual.constraintRows[index].lowerBound] = row
        }
        return rows
    }

    private static func areLinked<Key: Hashable>(_ first: Key, _ second: Key, through neighbors: [Key: [Key]]) -> Bool {
        var pending = [first]
        var seen: Set<Key> = [first]
        while let next = pending.popLast() {
            if next == second { return true }
            pending.append(contentsOf: (neighbors[next] ?? []).filter { seen.insert($0).inserted })
        }
        return false
    }

    private func centerConstraints() -> (anchors: [SketchRef: Point2], links: [SketchRef: [SketchRef]]) {
        var anchors = lockedPoints.filter { $0.key.role == .center }
        var links: [SketchRef: [SketchRef]] = [:]
        var fixedPoints: [Point2: SketchRef] = [.zero: .origin]
        func link(_ first: SketchRef, _ second: SketchRef) {
            links[first, default: []].append(second)
            links[second, default: []].append(first)
        }
        for (ref, point) in anchors {
            if let existing = fixedPoints[point] { link(existing, ref) }
            else { fixedPoints[point] = ref }
        }
        for constraint in draft.constraints {
            switch (constraint.kind, constraint.refs.count) {
            case (.coincident, 2):
                link(constraint.refs[0], constraint.refs[1])
                if constraint.refs.contains(.origin), let center = constraint.refs.first(where: { $0.role == .center }) {
                    anchors[center] = .zero
                }
            case (.concentric, 2):
                let centers = constraint.refs.map { ref in ref.entityId.map { SketchRef($0, .center) } ?? ref }
                link(centers[0], centers[1])
                if centers.contains(.origin), let center = centers.first(where: { $0 != .origin }) {
                    anchors[center] = .zero
                }
            case (.fixPoint, 1):
                guard let ref = constraint.refs.first, case .point(let position) = constraint.value else { continue }
                if ref.role == .center { anchors[ref] = position }
                if let existing = fixedPoints[position] { link(existing, ref) }
                else { fixedPoints[position] = ref }
            default:
                break
            }
        }
        return (anchors, links)
    }

    private func seedDrivenArcChords(into values: inout [Double]) {
        guard !drivenRadii.isEmpty else { return }
        var joints: [SketchRef: [SketchRef]] = [:]
        for constraint in draft.constraints where constraint.kind == .coincident && constraint.refs.count == 2 {
            let first = constraint.refs[0], second = constraint.refs[1]
            joints[first, default: []].append(second)
            joints[second, default: []].append(first)
        }
        for constraint in draft.constraints {
            guard case .scalar(let length) = constraint.value else { continue }
            let first: SketchRef, second: SketchRef
            switch (constraint.kind, constraint.refs.count) {
            case (.length, 1):
                guard let line = constraint.refs[0].entityId, let index = positions[line],
                      draft.entities[index].curve.kind == .line else { continue }
                (first, second) = (SketchRef(line, .start), SketchRef(line, .end))
            case (.distance, 2):
                (first, second) = (constraint.refs[0], constraint.refs[1])
            default:
                continue
            }
            let otherEnds = [second] + (joints[second] ?? [])
            for candidate in [first] + (joints[first] ?? []) {
                guard let id = candidate.entityId, candidate.role == .start || candidate.role == .end,
                      otherEnds.contains(SketchRef(id, candidate.role == .start ? .end : .start)) else { continue }
                seedDrivenArcChord(id, length: length, joints: joints, into: &values)
            }
        }
    }

    private func seedDrivenArcChord(_ id: CADID, length: Double, joints: [SketchRef: [SketchRef]],
                                    into values: inout [Double]) {
        guard !lockedCurves.contains(id), let index = positions[id],
              case .arc(let center, let priorRadius, let angle, let sweep) = draft.entities[index].curve,
              let radius = drivenRadii[id], SketchConstraint.linearDimensionRange.contains(length),
              length < 2 * radius else { return }
        let previousLength = 2 * priorRadius * sin(abs(sweep) / 2)
        if priorRadius == radius, abs(previousLength - length) <= 8 * length.ulp { return }

        // The chord has zero angular derivative at a semicircle. A large
        // linearized step there can stall or skip to a different arc branch.
        // Keep the arc bisector and major/minor choice when moving the chord.
        let minor = 2 * asin(length / (2 * radius))
        let magnitude = abs(sweep) > .pi ? 2 * .pi - minor : minor
        let resizedSweep = sweep < 0 ? -magnitude : magnitude
        let resizedAngle = angle + (sweep - resizedSweep) / 2
        let start = offsets[index]
        values[start + 3] = resizedAngle
        values[start + 4] = resizedSweep
        let arc = Curve.arc(center: center, radius: radius, startAngle: resizedAngle, sweep: resizedSweep)
        for role in [SketchRef.Role.start, .end] {
            guard let point = arc.point(role) else { continue }
            for endpoint in joints[SketchRef(id, role)] ?? [] {
                seedLineEndpoint(endpoint, at: point, into: &values)
            }
        }
    }

    private func splineOffset(of role: SketchRef.Role) -> Int? {
        switch role {
        case .start: 0
        case .control1: 2
        case .control2: 4
        case .end: 6
        default: nil
        }
    }

    func seedDraggedPoint(_ drag: SketchSolver.Drag, into values: inout [Double]) -> Bool {
        let role = drag.reference.role
        guard draft.coordinateSpace.contains(drag.position),
              let id = drag.reference.entityId, !lockedCurves.contains(id), let entity = positions[id] else { return false }
        let start = offsets[entity]
        switch draft.entities[entity].curve {
        case .line:
            guard role == .start || role == .end else { return false }
            let index = start + (role == .start ? 0 : 2)
            let destination = drag.position / scale
            values[index] = destination.x
            values[index + 1] = destination.y
        case .arc:
            guard role == .start || role == .end else { return false }
            let center = Point2(values[start], values[start + 1]) * scale
            let offset = drag.position - center
            guard offset != .zero else { return false }
            let angle = atan2(offset.y, offset.x)
            let priorStart = values[start + 3], priorSweep = values[start + 4]
            let first = role == .start ? angle : priorStart
            let last = role == .end ? angle : priorStart + priorSweep
            let magnitude = Curve.positiveAngle(priorSweep > 0 ? last - first : first - last)
            guard magnitude > 0 else { return false }
            values[start + 3] = first
            values[start + 4] = priorSweep > 0 ? magnitude : -magnitude
        case .circle:
            return false
        case .spline:
            guard let offset = splineOffset(of: role) else { return false }
            let destination = drag.position / scale
            values[start + offset] = destination.x
            values[start + offset + 1] = destination.y
        }
        return true
    }

    mutating func seededVariables() throws -> [Double] {
        var seeded = withDrivenRadii(variables)
        seedDrivenArcChords(into: &seeded)
        var seeds: [Int: Double] = [:]
        let (anchoredCenters, linkedCenters) = draft.constraints.contains { $0.kind == .tangentInside } ? centerConstraints() : ([:], [:])
        func offset(for ref: SketchRef) -> Int? {
            guard let id = ref.entityId, !lockedCurves.contains(id), let index = positions[id] else { return nil }
            switch draft.entities[index].curve {
            case .line: return offsets[index] + (ref.role == .end ? 2 : 0)
            case .arc, .circle: return offsets[index]
            case .spline: return splineOffset(of: ref.role).map { offsets[index] + $0 }
            }
        }
        func centerReference(_ ref: SketchRef) -> SketchRef? {
            guard let id = ref.entityId, let index = positions[id], draft.entities[index].curve.radius != nil else { return nil }
            return SketchRef(id, .center)
        }
        for constraint in draft.constraints where constraint.refs.count == 2 {
            let pair: [SketchRef], distance: Double
            switch constraint.kind {
            case .distance:
                guard case .scalar(let length) = constraint.value else { continue }
                pair = constraint.refs
                distance = length
            case .tangent, .tangentInside:
                pair = constraint.refs.compactMap(centerReference)
                guard pair.count == 2,
                      let firstID = pair[0].entityId, let secondID = pair[1].entityId,
                      let first = positions[firstID], let second = positions[secondID],
                      let a = draft.entities[first].curve.radius, let b = draft.entities[second].curve.radius else { continue }
                if constraint.kind == .tangentInside {
                    guard !Self.areLinked(firstID, secondID, through: equalRadiusNeighbors) else {
                        throw SketchError.invalid("Internal tangency requires different radii.")
                    }
                    guard !Self.areLinked(pair[0], pair[1], through: linkedCenters) else {
                        throw SketchError.invalid("Internally tangent curves need distinct centers.")
                    }
                    if let (newA, newB) = knownTangentRadii(pair[0], pair[1]) {
                        guard newA != newB else { throw SketchError.invalid("Internal tangency requires different radii.") }
                        distance = abs(newA - newB)
                        if (a < b) != (newA < newB) || distance <= SketchSolver.linearTolerance,
                           let from = draft.point(pair[0]), let to = draft.point(pair[1]), from != to {
                            // Seed along the previous center direction when the
                            // enclosing curve changes or the gap is near zero.
                            let delta = distance * simd_normalize(to - from)
                            let middle = from + (to - from) * 0.5
                            let fixedFirst = anchoredCenters[pair[0]], fixedSecond = anchoredCenters[pair[1]]
                            let firstCenter = (fixedFirst ?? fixedSecond.map { $0 - delta } ?? middle - delta * 0.5) / scale
                            let secondCenter = (fixedSecond ?? fixedFirst.map { $0 + delta } ?? middle + delta * 0.5) / scale
                            for (index, center) in [(first, firstCenter), (second, secondCenter)] {
                                seeded[offsets[index]] = center.x
                                seeded[offsets[index] + 1] = center.y
                            }
                        }
                    } else {
                        let firstRadius = tangentRadii[firstID]
                        if let fixedRadius = firstRadius ?? tangentRadii[secondID],
                           let firstCenter = anchoredCenters[pair[0]], let secondCenter = anchoredCenters[pair[1]] {
                            let gap = simd_distance(firstCenter, secondCenter)
                            let outerIsFirst = a >= b
                            let signedGap = (firstRadius != nil) == outerIsFirst ? gap : -gap
                            let previous = fixedRadius - signedGap
                            let alternate = fixedRadius + signedGap
                            let range = Curve.supportedRadiusRange
                            let roundoff = 8 * max(fixedRadius.ulp, gap.ulp)
                            if (previous < range.lowerBound - roundoff || previous > range.upperBound + roundoff)
                                && range.contains(alternate) {
                                // A driving center edit can require the previously inner
                                // curve to enclose its mate. The other branch has no valid radius.
                                alternateEnclosures[constraint.id] = !outerIsFirst
                                let free = firstRadius == nil ? first : second
                                seeded[offsets[free] + 2] = alternate / scale
                                for (index, center) in [(first, firstCenter), (second, secondCenter)] {
                                    seeded[offsets[index]] = center.x / scale
                                    seeded[offsets[index] + 1] = center.y / scale
                                }
                                continue
                            }
                        }
                        distance = abs(a - b)
                    }
                } else {
                    distance = a + b
                }
            default:
                continue
            }
            guard distance > 0, distance.isFinite, let a = draft.point(pair[0]), let b = draft.point(pair[1]),
                  simd_distance(a, b) <= 1e-10 else { continue }
            let first = offset(for: pair[0]), second = offset(for: pair[1])
            guard first != second else { continue }
            // A positive distance has no central-difference gradient at coincident points.
            let step = max(1e-7, min(0.01, distance / scale * 0.1))
            for endpoint in [first, second].compactMap({ $0 }) {
                seeds[endpoint] = max(step, seeds[endpoint] ?? 0)
            }
        }
        for (ordinal, entry) in seeds.sorted(by: { $0.key < $1.key }).enumerated() {
            let angle = Double.pi / 8 + Double(ordinal) * Double.pi * (3 - sqrt(5))
            seeded[entry.key] += entry.value * cos(angle)
            seeded[entry.key + 1] += entry.value * sin(angle)
        }
        return seeded
    }

    func unpack(_ values: [Double]) -> SketchDraft {
        var result = draft
        let limit = draft.coordinateSpace.coordinateLimit
        let scaledLimit = limit / scale
        func coordinate(_ scaled: Double) -> Double {
            if abs(scaled) == scaledLimit { return scaled.sign == .minus ? -limit : limit }
            return scaled * scale
        }
        func point(at index: Int) -> Point2 {
            Point2(coordinate(values[index]), coordinate(values[index + 1]))
        }
        func radius(_ id: CADID, _ scaled: Double) -> Double {
            // Restore the driving value if normalization alone rounded it.
            if let driven = drivenRadii[id], scaled == driven / scale { return driven }
            return scaled * scale
        }
        for position in result.entities.indices {
            let id = result.entities[position].id
            let index = offsets[position]
            if lockedCurves.contains(id) {
                let range = variableRange(for: position)
                if values[range].elementsEqual(variables[range]) { continue }
            }
            let p = point(at: index)
            switch result.entities[position].curve {
            case .line:
                result.entities[position].curve = .line(p, point(at: index + 2))
            case .circle:
                result.entities[position].curve = .circle(center: p, radius: radius(id, values[index + 2]))
            case .arc:
                result.entities[position].curve = .arc(center: p, radius: radius(id, values[index + 2]),
                                                       startAngle: values[index + 3], sweep: values[index + 4])
            case .spline:
                result.entities[position].curve = .spline(start: p, control1: point(at: index + 2),
                                                           control2: point(at: index + 4), end: point(at: index + 6))
            }
        }
        return result
    }

    func residual(_ values: [Double], drag: SketchSolver.Drag?) throws -> Residual {
        let entities = unpack(values).entities
        var result = Residual()
        func invalid() -> SketchError { .invalid("Select geometry compatible with the constraint.") }
        func curve(_ ref: SketchRef) throws -> Curve {
            guard let id = ref.entityId, let index = positions[id] else { throw invalid() }
            return entities[index].curve
        }
        func point(_ ref: SketchRef) throws -> Point2 {
            if ref == .origin { return .zero }
            guard let position = try curve(ref).point(ref.role) else { throw invalid() }
            return position
        }
        func line(_ ref: SketchRef) throws -> (Point2, Point2) {
            guard ref.role == .entity, case .line(let a, let b) = try curve(ref) else { throw invalid() }
            return (a, b)
        }
        func vector(_ ref: SketchRef) throws -> Point2 {
            let (a, b) = try line(ref)
            return b - a
        }
        func radius(_ ref: SketchRef) throws -> Double {
            guard ref.role == .entity, let radius = try curve(ref).radius else { throw invalid() }
            return radius
        }
        func center(_ ref: SketchRef) throws -> Point2 {
            if ref == .origin { return .zero }
            guard ref.role == .entity || ref.role == .center, let position = try curve(ref).point(.center) else { throw invalid() }
            return position
        }
        func initialCurve(_ ref: SketchRef) throws -> Curve {
            guard let id = ref.entityId, let index = positions[id] else { throw invalid() }
            return draft.entities[index].curve
        }
        func signedDistance(_ p: Point2, from a: Point2, to b: Point2) -> Double {
            let direction = b - a, delta = p - a
            return (direction.x * delta.y - direction.y * delta.x) / max(1e-12, simd_length(direction))
        }
        func tangency(_ first: SketchRef, _ second: SketchRef, inside: Bool, outerOverride: Bool?) throws -> Double {
            guard first != second, first.role == .entity, second.role == .entity else { throw invalid() }
            if let a = try curve(first).radius, let b = try curve(second).radius {
                let firstCenter = try center(first), secondCenter = try center(second)
                let spacing = simd_distance(firstCenter, secondCenter)
                guard inside else { return spacing - a - b }
                let known = knownTangentRadii(first, second)
                let (seedA, seedB) = try known ?? (initialCurve(first).radius ?? 0, initialCurve(second).radius ?? 0)
                let outerIsFirst = outerOverride ?? (seedA >= seedB)
                let gap = outerIsFirst ? a - b : b - a
                let error = spacing - gap
                // A residual below the sketch's absolute tolerance can still
                // leave close-radius curves concentric or overlapping.
                let roundoff = 8 * max(a.ulp, b.ulp, firstCenter.x.ulp, firstCenter.y.ulp,
                                       secondCenter.x.ulp, secondCenter.y.ulp)
                let expectedGap = known.map { abs($0.0 - $0.1) } ?? gap
                let tolerance = min(SketchSolver.linearTolerance, max(roundoff, min(gap, expectedGap) * 0.001))
                result.internalTangencySatisfied = result.internalTangencySatisfied && gap > 0 && spacing > 0
                    && abs(error) <= tolerance && abs(gap - expectedGap) <= tolerance
                return error
            }
            guard !inside else { throw invalid() }
            let straight = try curve(first).kind == .line ? first : second
            let round = straight == first ? second : first
            let (a, b) = try line(straight)
            let distance = try signedDistance(center(round), from: a, to: b)
            if !preservesLineTangencySide { return try abs(distance) - radius(round) }
            guard case .line(let start, let end) = try initialCurve(straight),
                  let seed = try initialCurve(round).point(.center) else { throw invalid() }
            let sign = signedDistance(seed, from: start, to: end) < 0 ? -1.0 : 1.0
            return try sign * distance - radius(round)
        }
        func linear(_ value: Double) { result.add(value, scale: scale) }
        func difference(_ delta: Point2) { linear(delta.x); linear(delta.y) }
        func angle(_ value: Double, period: Double = 2 * .pi) {
            result.add(value.remainder(dividingBy: period), scale: 1, angle: .periodic(period))
        }
        func direction(_ ref: SketchRef) throws -> Double {
            let value = try vector(ref)
            return atan2(value.y, value.x)
        }
        func awayFromJoin(_ ref: SketchRef, on curve: Curve) throws -> Double {
            guard ref.role.isEndpoint else { throw invalid() }
            let reversing = ref.role == .end
            let travel: Double
            switch curve {
            case .line(let a, let b):
                let vector = b - a
                travel = atan2(vector.y, vector.x)
            case .arc(_, _, let start, let sweep):
                travel = start + (reversing ? sweep : 0) + (sweep < 0 ? -.pi / 2 : .pi / 2)
            case .circle, .spline:
                throw invalid()
            }
            return travel + (reversing ? .pi : 0)
        }
        for constraint in draft.constraints {
            let start = result.values.count
            let kind = constraint.kind, refs = constraint.refs
            guard refs.count == kind.referenceCount else { throw invalid() }
            var dimension = 0.0
            if kind.hasScalar {
                guard case .scalar(let value) = constraint.value, value.isFinite else {
                    throw SketchError.invalid("Enter a finite driving dimension.")
                }
                if kind == .angle {
                    guard value > 0, value < 2 * .pi else {
                        throw SketchError.invalid("Enter an angle greater than 0° and less than 360°.")
                    }
                } else if kind == .radius {
                    guard Curve.supportedRadiusRange.contains(value) else {
                        throw SketchError.invalid("Enter a driving radius of at least 0.001 mm and at most 100,000 mm.")
                    }
                } else {
                    guard SketchConstraint.linearDimensionRange.contains(value) else {
                        throw SketchError.invalid("Enter a driving length of at least 0.001 mm and at most 200,000 mm.")
                    }
                }
                dimension = value
            } else if kind != .fixPoint && constraint.value != nil { throw invalid() }
            switch kind {
            case .coincident: difference(try point(refs[0]) - point(refs[1]))
            case .concentric: difference(try center(refs[0]) - center(refs[1]))
            case .tangent, .tangentInside:
                linear(try tangency(refs[0], refs[1], inside: kind == .tangentInside,
                                    outerOverride: alternateEnclosures[constraint.id]))
            case .tangentAtJoin:
                let first = try curve(refs[0]), second = try curve(refs[1])
                guard SketchConstraint.supportsTangentJoin(first.kind, second.kind) else {
                    throw invalid()
                }
                // Outgoing tangents must oppose one another to keep the join smooth without a cusp.
                angle(try awayFromJoin(refs[1], on: second) - awayFromJoin(refs[0], on: first) - .pi)
            case .horizontal: angle(try direction(refs[0]), period: .pi)
            case .vertical: angle(try direction(refs[0]) - .pi / 2, period: .pi)
            case .horizontalAlignment, .verticalAlignment:
                guard refs[0] != refs[1] else { throw invalid() }
                let coordinate = kind == .horizontalAlignment ? 1 : 0
                linear(try point(refs[0])[coordinate] - point(refs[1])[coordinate])
            case .parallel: angle(try direction(refs[1]) - direction(refs[0]), period: .pi)
            case .perpendicular: angle(try direction(refs[1]) - direction(refs[0]) - .pi / 2, period: .pi)
            case .equalLength: linear(try simd_length(vector(refs[0])) - simd_length(vector(refs[1])))
            case .equalRadius: linear(try radius(refs[0]) - radius(refs[1]))
            case .distance: linear(try simd_distance(point(refs[0]), point(refs[1])) - dimension)
            case .length: linear(try simd_length(vector(refs[0])) - dimension)
            case .radius: linear(try radius(refs[0]) - dimension)
            case .angle: angle(try direction(refs[1]) - direction(refs[0]) - dimension)
            case .midpoint:
                let (a, b) = try line(refs[1])
                difference(try point(refs[0]) - (a + b) * 0.5)
            case .fixPoint:
                guard case .point(let position) = constraint.value,
                      draft.coordinateSpace.contains(position) else { throw invalid() }
                if refs[0].role == .entity {
                    guard let midpoint = try curve(refs[0]).lineMidpoint else { throw invalid() }
                    difference(midpoint - position)
                } else {
                    difference(try point(refs[0]) - position)
                }
            case .lockCurve:
                guard refs[0].role == .entity, let id = refs[0].entityId,
                      let index = positions[id] else { throw invalid() }
                let first = offsets[index]
                switch draft.entities[index].curve.kind {
                case .line:
                    throw invalid()
                case .spline:
                    for variable in variableRange(for: index) { linear((values[variable] - variables[variable]) * scale) }
                case .circle, .arc:
                    for variable in first..<(first + 3) { linear((values[variable] - variables[variable]) * scale) }
                    if draft.entities[index].curve.kind == .arc {
                        angle(values[first + 3] - variables[first + 3])
                        result.add(values[first + 4] - variables[first + 4], scale: 1, angle: .signed)
                    }
                }
            }
            result.constraintRows.append(start..<result.values.count)
        }
        if let drag {
            let delta = try point(drag.reference) - drag.position
            if let tolerance = drag.cursorTolerance {
                // In the nearby solve the pointer attracts the handle while the
                // driving constraints keep their full precision and acceptance checks.
                let pointerScale = scale * max(1, 4 * (sqrt(tolerance) / sqrt(SketchSolver.linearTolerance)))
                result.nearbyDrag = (delta, tolerance)
                result.add(delta.x, scale: pointerScale)
                result.add(delta.y, scale: pointerScale)
            } else {
                difference(delta)
            }
        }
        return result
    }

    func variableRows(in residual: Residual, drag: SketchSolver.Drag?, includingLockedCurves: Bool) -> [[Int]] {
        var dependencies = Array(repeating: [Int](), count: variables.count)
        func include(_ entity: Int, rows: Range<Int>) {
            // Locked variables are constants during a solve. Their independent
            // rows only participate when classifying rank and redundancy.
            guard includingLockedCurves || !lockedCurves.contains(draft.entities[entity].id) else { return }
            for variable in variableRange(for: entity) { dependencies[variable].append(contentsOf: rows) }
        }
        for (constraint, rows) in zip(draft.constraints, residual.constraintRows) {
            let entities = Set(constraint.refs.compactMap { ref in ref.entityId.flatMap { positions[$0] } })
            for entity in entities { include(entity, rows: rows) }
        }
        if let drag, let id = drag.reference.entityId, let entity = positions[id] {
            include(entity, rows: (residual.values.count - 2)..<residual.values.count)
        }
        return dependencies
    }
}

/// Thin SVD of the scaled Jacobian. Damping acts on its singular values.
private struct Factorization {
    let rows: Int
    let columns: Int
    var left: [Double] = []
    var right: [Double] = []
    var singular: [Double] = []
    var rank: Int {
        let cutoff = max(1e-8, (singular.first ?? 0) * 1e-7)
        return singular.prefix { $0 > cutoff }.count
    }

    init?(rows: Int, columns: Int, matrix: [Double], vectors: Bool = true, expired: () -> Bool = { false }) {
        self.rows = rows; self.columns = columns
        guard rows > 0, columns > 0 else { return }
        guard rows <= Int32.max, columns <= Int32.max, matrix.allSatisfy(\.isFinite) else { return nil }
        let size = min(rows, columns)
        var m = Int32(rows), n = Int32(columns)
        var lda = m, ldu = vectors ? m : 1, ldvt = vectors ? Int32(size) : 1
        var job = vectors ? Int8(83) : Int8(78) // 'S' or 'N'
        var working = matrix
        singular = Array(repeating: 0, count: size)
        left = Array(repeating: 0, count: vectors ? rows * size : 1)
        right = Array(repeating: 0, count: vectors ? columns * size : 1)
        var integerWork = Array(repeating: Int32(0), count: 8 * size)
        var workCount: Int32 = -1, info: Int32 = 0
        var query = 0.0
        dgesdd_(&job, &m, &n, &working, &lda, &singular, &left, &ldu, &right, &ldvt,
                &query, &workCount, &integerWork, &info)
        guard info == 0, query >= 1, query <= Double(Int32.max), !expired() else { return nil }
        workCount = Int32(query.rounded(.up))
        var work = Array(repeating: 0.0, count: Int(workCount))
        dgesdd_(&job, &m, &n, &working, &lda, &singular, &left, &ldu, &right, &ldvt,
                &work, &workCount, &integerWork, &info)
        if info > 0, !expired() {
            // The faster driver can fail to diagonalize an ill-conditioned system.
            // Retry from the original Jacobian with the QR-based SVD driver.
            working = matrix
            var secondJob = job
            workCount = -1
            dgesvd_(&job, &secondJob, &m, &n, &working, &lda, &singular, &left, &ldu, &right, &ldvt,
                    &query, &workCount, &info)
            guard info == 0, query >= 1, query <= Double(Int32.max), !expired() else { return nil }
            workCount = Int32(query.rounded(.up))
            work = Array(repeating: 0.0, count: Int(workCount))
            dgesvd_(&job, &secondJob, &m, &n, &working, &lda, &singular, &left, &ldu, &right, &ldvt,
                    &work, &workCount, &info)
        }
        if info != 0 { return nil }
    }

    func step(_ residual: [Double], damping: Double) -> [Double] {
        var result = Array(repeating: 0.0, count: columns)
        for (i, sigma) in singular.enumerated() {
            let projection = (0..<rows).reduce(0.0) { $0 + left[i * rows + $1] * residual[$1] }
            let weight = -projection * sigma / (sigma * sigma + damping)
            for column in 0..<columns { result[column] += right[column * singular.count + i] * weight }
        }
        return result
    }
}
