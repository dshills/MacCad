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
                if draft.linkedOutlineEntities.contains(entity) { throw SketchError.invalid("Make the linked offset independent before dragging its curves.") }
                if draft.linkedPatternEntities.contains(entity) { throw SketchError.invalid("Drag the pattern source curves or make the pattern independent.") }
                if draft.linkedMirrorEntities.contains(entity) { throw SketchError.invalid("Drag the mirror’s source or axis, or make the mirrored copy independent.") }
            }
            let outlineDraft = draft.linkedSketchCopySourceDraft
            let authored = try solveDraft(outlineDraft.outlineSourceDraft, drag: drag, expired: expired)
            // Linked geometry follows the solved source without contributing free variables.
            var replayed = draft
            if authored.status.accepted {
                replayed = try outlineDraft.replayingOutlineOffsets(on: authored.sketch)
                if draft.hasLinkedSketchCopies { replayed = try draft.replayingLinkedSketchCopies(on: replayed) }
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
        if components.count == 1 { return try solveComponent(draft, drag: drag, expired: expired) }
        var proposed = draft
        var degreesOfFreedom = 0
        var linear = 0.0, angular = 0.0
        var failure: SketchSolution.Status?
        for component in components {
            if expired() { failure = .nonconvergent; break }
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
            for (index, entity) in zip(component.indices, result.sketch.entities) { proposed.entities[index] = entity }
        }
        return SketchSolution(status: failure ?? (degreesOfFreedom == 0 ? .fullyConstrained : .underconstrained),
                              sketch: failure == nil ? proposed : draft, linearResidual: linear, angularResidual: angular,
                              degreesOfFreedom: failure == nil ? degreesOfFreedom : nil)
    }

    private func solveComponent(_ draft: SketchDraft, drag: Drag?, expired: () -> Bool) throws -> SketchSolution {
        if expired() { return solution(.nonconvergent, draft, Residual()) }
        var system = Equations(try draft.seedingAnalyticProfiles())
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
        if canRetry(result), !expired(), let incidences = system.seededCurveIncidences(from: endpointSeed ?? initial) {
            result = try solve(system, from: incidences, drag: drag, expired: expired)
        }
        if canRetry(result), !expired(), let projected = system.seededProjectedArcEnds(from: endpointSeed ?? initial) {
            result = try solve(system, from: projected, drag: drag, expired: expired)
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
        var lastStep: (factor: SketchFactorization, maximum: Double)?
        var currentFactor: SketchFactorization?
        var pattern: JacobianPattern?
        var workspace = JacobianWorkspace()
        var trial = Residual()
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
                        if (try? system.evaluate(candidate, drag: drag, into: &trial)) != nil, trial.accepted,
                           let candidateHard = try? system.residual(candidate, drag: nil),
                           nearby ? candidateHard.norm < hard.norm : trial.norm < residual.norm {
                            let refined = system.unpack(candidate)
                            if refined.entities.allSatisfy({ $0.curve.isValid(in: refined.coordinateSpace) }) {
                                values = candidate; hard = candidateHard; sketch = refined
                            }
                        }
                    }
                }
                // Restore exact dimensions and clean up numerical overshoot
                // at the coordinate bounds when the constraints still hold.
                let bounded = system.withSolvedLimits(values)
                if bounded != values, (try? system.evaluate(bounded, drag: drag, into: &trial)) != nil, trial.accepted {
                    let refined = system.unpack(bounded)
                    if refined.entities.allSatisfy({ $0.curve.isValid(in: draft.coordinateSpace) }) {
                        values = bounded
                        hard = drag == nil ? trial : try system.residual(bounded, drag: nil)
                        sketch = refined
                    }
                }
                guard let rankPattern = system.jacobianPattern(for: hard, drag: nil,
                                                               includingLockedCurves: true, expired: expired),
                      let decomposition = try factor(system, values, hard, drag: nil, pattern: rankPattern,
                                                     forRank: true, workspace: &workspace, expired: expired),
                      !expired() else {
                    return solution(.nonconvergent, draft, hard)
                }
                guard sketch.entities.allSatisfy({ $0.curve.isValid(in: sketch.coordinateSpace) }) else {
                    return solution(.inconsistent, draft, residual)
                }
                let rank = decomposition.rank
                if rank < hard.values.count - hard.boundRows.count { return solution(.redundant, draft, hard) }
                let degreesOfFreedom = values.count - rank
                return solution(degreesOfFreedom == 0 ? .fullyConstrained : .underconstrained, sketch, hard,
                                degreesOfFreedom: degreesOfFreedom)
            }
            let decomposition: SketchFactorization
            if let cached = currentFactor {
                decomposition = cached
            } else {
                if pattern == nil {
                    pattern = system.jacobianPattern(for: residual, drag: drag,
                                                     includingLockedCurves: false, expired: expired)
                }
                guard let activePattern = pattern,
                      let computed = try factor(system, values, residual, drag: drag, pattern: activePattern,
                                                forRank: false, workspace: &workspace, expired: expired) else {
                    return solution(.nonconvergent, draft, residual)
                }
                currentFactor = computed
                decomposition = computed
            }
            let step = decomposition.step(residual.scaled, damping: damping)
            let candidate = system.withLockedCurves(zip(values, step).map(+))
            guard candidate.allSatisfy(\.isFinite) else { return solution(.nonconvergent, draft, residual) }
            if (try? system.evaluate(candidate, drag: drag, into: &trial)) != nil, trial.norm < residual.norm {
                values = candidate
                swap(&residual, &trial)
                currentFactor = nil
                damping = max(1e-12, damping * 0.3)
                if residual.accepted { lastStep = (decomposition, step.reduce(0) { max($0, abs($1)) }) }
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
                        drag: Drag?, pattern: JacobianPattern, forRank: Bool,
                        workspace: inout JacobianWorkspace, expired: () -> Bool) throws -> SketchFactorization? {
        let rows = pattern.rows, columns = pattern.columns
        guard rows > 0, columns > 0 else { return SketchFactorization(rows: rows, columns: columns, matrix: []) }

        workspace.prepare(rows: rows, columns: columns, values: values, baseSteps: system.steps, forRank: forRank)
        let rankRows = forRank ? system.rankRowOverrides(values, in: residual) : [:]

        for group in pattern.groups {
            if expired() { return nil }
            for column in group { workspace.workValues[column] = values[column] + workspace.steps[column] }
            try system.evaluate(workspace.workValues, drag: drag, into: &workspace.upper)
            for column in group { workspace.workValues[column] = values[column] - workspace.steps[column] }
            try system.evaluate(workspace.workValues, drag: drag, into: &workspace.lower)
            for column in group { workspace.workValues[column] = values[column] }

            for column in group {
                let colStart = column * rows, denominator = 2 * workspace.steps[column]
                for row in pattern.dependencies[column] {
                    // Trim limits restrict where the point can slide, without consuming a degree of freedom.
                    if forRank && residual.boundRows.contains(row) { continue }
                    let value: Double
                    if let override = rankRows[row] {
                        value = override[column, default: 0]
                    } else {
                        let rawDifference = (workspace.upper.values[row] / workspace.upper.scales[row])
                            - (workspace.lower.values[row] / workspace.lower.scales[row])
                        let difference = residual.angles[row]?.period.map { rawDifference.remainder(dividingBy: $0) }
                            ?? rawDifference
                        value = difference / denominator
                    }
                    workspace.matrix[colStart + row] = value
                    if forRank { workspace.rowMaximum[row] = max(workspace.rowMaximum[row], abs(value)) }
                }
            }
        }
        if forRank {
            // Normalize sensitivity for rank classification only. The optimization
            // step still uses the original Jacobian and its matching residual weights.
            for column in values.indices {
                let start = column * rows, affected = pattern.dependencies[column]
                for row in affected where workspace.rowMaximum[row] > 1e-12 {
                    workspace.matrix[start + row] /= workspace.rowMaximum[row]
                }
                let maximum = affected.reduce(0.0) { max($0, abs(workspace.matrix[start + $1])) }
                if maximum > 1e-12 {
                    for row in affected { workspace.matrix[start + row] /= maximum }
                }
            }
        }
        guard !expired() else { return nil }
        return SketchFactorization(rows: rows, columns: columns, matrix: workspace.matrix, vectors: !forRank, expired: expired)
    }
}

private struct JacobianPattern {
    let rows: Int, columns: Int
    let dependencies: [[Int]], groups: [[Int]]
}

private struct JacobianWorkspace {
    var workValues: [Double] = [], steps: [Double] = [], matrix: [Double] = [], rowMaximum: [Double] = []
    var upper = Residual(), lower = Residual()

    private static func zero(_ buffer: inout [Double], count: Int) {
        if buffer.count != count { buffer = Array(repeating: 0, count: count) }
        else { buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
    }

    mutating func prepare(rows: Int, columns: Int, values: [Double], baseSteps: [Double], forRank: Bool) {
        workValues = values
        steps = values.indices.map { max(baseSteps[$0], 32 * Double.ulpOfOne * max(1, abs(values[$0]))) }
        Self.zero(&matrix, count: rows * columns)
        if forRank { Self.zero(&rowMaximum, count: rows) }
    }
}

private func reachable<Key: Hashable>(from start: Key, through neighbors: [Key: [Key]]) -> Set<Key> {
    var visited: Set<Key> = [start], queue = [start], head = 0
    while head < queue.count {
        let current = queue[head]; head += 1
        for next in neighbors[current] ?? [] where visited.insert(next).inserted { queue.append(next) }
    }
    return visited
}

private func addUndirectedEdge<Key: Hashable>(_ first: Key, _ second: Key, to graph: inout [Key: [Key]]) {
    graph[first, default: []].append(second)
    graph[second, default: []].append(first)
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
            while parent[root] != root { parent[root] = parent[parent[root]]; root = parent[root] }
            return root
        }
        func entityIndex(_ ref: SketchRef) throws -> Int? {
            if ref == .origin { return nil }
            guard let id = ref.entityId, let index = indices[id],
                  (ref.role == .point) == (draft.entities[index].curve.kind == .point) else {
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
        case periodic(Double), signed
        var period: Double? { if case .periodic(let value) = self { return value }; return nil }
    }

    var values: [Double] = [], scales: [Double] = [], angles: [Angle?] = [], constraintRows: [Range<Int>] = []
    var boundRows: Set<Int> = []
    private var boundedDistance = 0.0
    var internalTangencySatisfied = true
    var nearbyDrag: (delta: Point2, tolerance: Double)?

    var scaled: [Double] { values.indices.map { values[$0] / scales[$0] } }
    var norm: Double {
        var sum = 0.0
        for index in values.indices { let s = values[index] / scales[index]; sum += s * s }
        return sum
    }
    var linear: Double { max(maximum(angle: false), boundedDistance) }
    var angular: Double { maximum(angle: true) }
    var accepted: Bool {
        internalTangencySatisfied && linear <= SketchSolver.linearTolerance && angular <= SketchSolver.angularTolerance
            && (nearbyDrag.map { simd_length($0.delta) <= $0.tolerance } ?? true)
    }

    mutating func reset(constraintCount: Int) {
        values.removeAll(keepingCapacity: true); scales.removeAll(keepingCapacity: true)
        angles.removeAll(keepingCapacity: true); constraintRows.removeAll(keepingCapacity: true)
        boundRows.removeAll(keepingCapacity: true); boundedDistance = 0
        if constraintRows.capacity < constraintCount { constraintRows.reserveCapacity(constraintCount) }
        internalTangencySatisfied = true; nearbyDrag = nil
    }

    mutating func add(_ value: Double, scale: Double, angle: Angle? = nil) {
        values.append(value); scales.append(scale); angles.append(angle)
    }

    mutating func addBound(_ value: Double, normal: Double, scale: Double) {
        boundRows.insert(values.count)
        boundedDistance = max(boundedDistance, hypot(normal, value))
        add(value, scale: scale)
    }

    private func maximum(angle: Bool) -> Double {
        let limit = nearbyDrag == nil ? values.count : values.count - 2
        var best = 0.0
        for index in 0..<limit where (angles[index] != nil) == angle { best = max(best, abs(values[index])) }
        return best
    }
}

private struct ConstraintTopology {
    var lockedCurves: Set<CADID> = []
    var drivenRadii: [CADID: Double] = [:], tangentRadii: [CADID: Double] = [:]
    var equalRadiusNeighbors: [CADID: [CADID]] = [:]
    var coincidentLinks: [SketchRef: [SketchRef]] = [:], linkageLinks: [SketchRef: [SketchRef]] = [:]
    var axisLinks: [[SketchRef: [SketchRef]]] = [[:], [:]]
    var lineAxes: [CADID: Int] = [:], lineLengths: [CADID: Double] = [:]
    var fixedPoints: [SketchRef: Point2] = [.origin: .zero]
    var centerAnchors: [SketchRef: Point2] = [:], centerLinks: [SketchRef: [SketchRef]] = [:]
    var distanceIndices: [Int] = [], minimumLengthIndices: [Int] = [], pointOnCurveIndices: [Int] = []
    var axisDistanceIndices: [Int] = []
    var hasLineTangency = false

    init(_ draft: SketchDraft, positions: [CADID: Int]) {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        var explicitFixedPoints: [SketchRef: Point2] = [:], tangencyAnchors: [SketchRef: Point2] = [:]
        var fixedByPosition: [Point2: SketchRef] = [.zero: .origin]
        var hasTangentInside = false
        func linkFixedCenter(_ ref: SketchRef, at point: Point2) {
            if let existing = fixedByPosition[point] { addUndirectedEdge(existing, ref, to: &centerLinks) }
            else { fixedByPosition[point] = ref }
        }
        func linkPoint(_ first: SketchRef, _ second: SketchRef) {
            addUndirectedEdge(first, second, to: &linkageLinks)
            addUndirectedEdge(first, second, to: &axisLinks[0])
            addUndirectedEdge(first, second, to: &axisLinks[1])
        }
        for (index, constraint) in draft.constraints.enumerated() {
            let refs = constraint.refs
            switch (constraint.kind, refs.count) {
            case (.lockCurve, _):
                if refs.first?.role == .entity, let id = refs.first?.entityId { lockedCurves.insert(id) }
            case (.radius, _):
                if let first = refs.first?.entityId, case .scalar(let value) = constraint.value,
                   Curve.supportedRadiusRange.contains(value) { drivenRadii[first] = value }
            case (.equalRadius, 2):
                if let a = refs[0].entityId, let b = refs[1].entityId {
                    addUndirectedEdge(a, b, to: &equalRadiusNeighbors)
                }
            case (.coincident, 2):
                let first = refs[0], second = refs[1]
                addUndirectedEdge(first, second, to: &coincidentLinks)
                linkPoint(first, second)
                addUndirectedEdge(first, second, to: &centerLinks)
                if refs.contains(.origin), let other = refs.first(where: { $0 != .origin }) {
                    if other.entityId != nil { tangencyAnchors[other] = .zero }
                    if other.role == .center { centerAnchors[other] = .zero }
                }
            case (.concentric, 2):
                let centers = refs.map { ref in ref.entityId.map { SketchRef($0, .center) } ?? ref }
                addUndirectedEdge(centers[0], centers[1], to: &centerLinks)
                if centers.contains(.origin), let center = centers.first(where: { $0 != .origin }) {
                    centerAnchors[center] = .zero
                    if center.entityId != nil { tangencyAnchors[center] = .zero }
                }
            case (.horizontalAlignment, 2), (.verticalAlignment, 2):
                addUndirectedEdge(refs[0], refs[1], to: &axisLinks[constraint.kind == .horizontalAlignment ? 1 : 0])
            case (.horizontal, 1), (.vertical, 1):
                if let id = refs[0].entityId {
                    let axis = constraint.kind == .horizontal ? 0 : 1
                    lineAxes[id] = axis
                    addUndirectedEdge(SketchRef(id, .start), SketchRef(id, .end), to: &axisLinks[1 - axis])
                }
            case (.length, _):
                if constraint.value == .scalar(minimum) { minimumLengthIndices.append(index) }
                if refs.count == 1, let id = refs[0].entityId, case .scalar(let length) = constraint.value,
                   SketchConstraint.linearDimensionRange.contains(length) { lineLengths[id] = length }
            case (.distance, 2):
                distanceIndices.append(index)
            case (.horizontalDistance, 2), (.verticalDistance, 2):
                axisDistanceIndices.append(index)
            case (.pointOnCurve, 2):
                pointOnCurveIndices.append(index)
            case (.fixPoint, 1):
                if case .point(let position) = constraint.value {
                    let ref = refs[0]
                    explicitFixedPoints[ref] = position
                    tangencyAnchors[ref] = position
                    if ref.role == .center { centerAnchors[ref] = position }
                    if position == .zero { linkPoint(ref, .origin) }
                    linkFixedCenter(ref, at: position)
                }
            case (.tangentInside, _):
                hasTangentInside = true
            case (.tangent, _):
                if !hasLineTangency, refs.contains(where: { ref in
                    ref.entityId.flatMap { positions[$0] }.map { draft.entities[$0].curve.kind == .line } == true
                }) { hasLineTangency = true }
            default: break
            }
        }
        for id in lockedCurves {
            guard let index = positions[id] else { continue }
            let curve = draft.entities[index].curve
            if let radius = curve.radius { drivenRadii[id] = radius }
            for role in [SketchRef.Role.center, .start, .end, .control1, .control2] {
                guard let point = curve.point(role) else { continue }
                let ref = SketchRef(id, role)
                fixedPoints[ref] = point
                if role == .center {
                    if centerAnchors[ref] == nil { centerAnchors[ref] = point }
                    linkFixedCenter(ref, at: point)
                }
            }
        }
        for (ref, position) in explicitFixedPoints { fixedPoints[ref] = position }

        // Carry a driving radius through equal-radius relations.
        var radiusQueue = draft.entities.map(\.id).filter { drivenRadii[$0] != nil }, head = 0
        while head < radiusQueue.count {
            let id = radiusQueue[head]; head += 1
            for neighbor in equalRadiusNeighbors[id] ?? [] where drivenRadii[neighbor] == nil {
                drivenRadii[neighbor] = drivenRadii[id]
                radiusQueue.append(neighbor)
            }
        }
        tangentRadii = drivenRadii
        if hasTangentInside {
            for entity in draft.entities where entity.curve.kind == .arc && tangentRadii[entity.id] == nil {
                let id = entity.id
                guard let center = tangencyAnchors[SketchRef(id, .center)],
                      let endpoint = tangencyAnchors[SketchRef(id, .start)] ?? tangencyAnchors[SketchRef(id, .end)]
                else { continue }
                let radius = simd_distance(center, endpoint)
                if Curve.supportedRadiusRange.contains(radius) { tangentRadii[id] = radius }
            }
        }
    }
}

extension SketchDraft {
    /// Recognize intact arc guides by constraint references, independent of entity or ledger order.
    public func dimensionedArcs() -> [ArcDimensions] {
        guard entities.count >= 4, constraints.contains(where: { $0.kind == .angle }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).guidedArcs(in: self).map(\.dimensions)
    }

    public func dimensionedKeyways() -> [KeywayDimensions] {
        guard entities.count >= 5, constraints.contains(where: { $0.kind == .midpoint }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).keyways(in: self).map(\.dimensions)
    }

    public func dimensionedKeyholes() -> [KeyholeDimensions] {
        guard entities.count >= 6, constraints.contains(where: { $0.kind == .radius }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).keyholes(in: self).map(\.dimensions)
    }

    public func dimensionedBelts() -> [BeltDimensions] {
        guard entities.count >= 5, constraints.contains(where: { $0.kind == .tangentAtJoin }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).belts(in: self).map(\.dimensions)
    }

    public func dimensionedSplinedShafts() -> [SplinedShaftDimensions] {
        guard entities.count >= 6 * Self.splinedShaftTeethRange.lowerBound,
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).splinedShafts(in: self).map(\.dimensions)
    }

    public func dimensionedDogboneRectangles() -> [RoundedRectangleDimensions] {
        guard entities.count >= 16, constraints.contains(where: { $0.kind == .pointOnCurve }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).relievedRectangles(in: self).filter { $0.tBoneAxis == nil }.map(\.dimensions)
    }

    public func dimensionedTBoneRectangles() -> [RoundedRectangleDimensions] {
        guard entities.count >= 8, constraints.contains(where: { $0.kind == .horizontalAlignment || $0.kind == .verticalAlignment }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).relievedRectangles(in: self).filter { $0.tBoneAxis != nil }.map(\.dimensions)
    }

    public func angledRectangles() -> [RectangleDimensions] {
        guard entities.count >= 7, constraints.contains(where: { $0.kind == .angle }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).angledRectangles(in: self).map(\.dimensions)
    }

    public func angledRegularPolygons() -> [PolygonDimensions] {
        guard entities.count >= 7, constraints.contains(where: { $0.kind == .midpoint }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).angledRegularPolygons(in: self).map(\.dimensions)
    }

    public func angledRoundedRectangles() -> [RoundedRectangleDimensions] {
        guard entities.count >= 15, constraints.contains(where: { $0.kind == .angle }),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return AnalyticProfileRelations(self).angledRoundedRectangles(in: self).map(\.dimensions)
    }
}

private extension SketchDraft {
    func seedingAnalyticProfiles() throws -> Self {
        guard entities.count >= 3 else { return self }
        let hasRadius = entities.contains(where: { $0.curve.kind == .arc }) && constraints.contains(where: { $0.kind == .radius })
        let hasAngle = constraints.contains(where: { $0.kind == .angle })
        let hasRectangles = hasAngle && entities.count >= 7 && entities.contains(where: { $0.construction && $0.curve.kind == .point })
        guard hasRadius || (hasAngle && entities.count >= 7) else { return self }
        let hasMidpoint = constraints.contains(where: { $0.kind == .midpoint })
        let hasLength = constraints.contains(where: { $0.kind == .length })
        let hasGuides = entities.count >= 4 && hasMidpoint && hasAngle
        let hasAlignment = constraints.contains { $0.kind == .horizontalAlignment || $0.kind == .verticalAlignment }
        let hasAxisGuides = hasLength && hasAlignment
        let hasBelts = hasLength && entities.count >= 5 && constraints.contains(where: { $0.kind == .tangentAtJoin })
        let hasKeyways = entities.count >= 5 && hasMidpoint && hasLength
        let hasSplines = hasLength && entities.count >= 6 * Self.splinedShaftTeethRange.lowerBound
            && constraints.contains(where: { $0.kind == .perpendicular })
        let hasDogbones = entities.count >= 16 && hasRadius && constraints.contains(where: { $0.kind == .pointOnCurve })
        let hasReliefs = hasDogbones || (entities.count >= 8 && hasRadius && hasAlignment && constraints.contains { $0.kind == .distance })
        guard hasGuides || hasAxisGuides || hasKeyways || hasSplines || hasBelts || hasReliefs else { return self }
        let index = AnalyticProfileRelations(self)
        var result = self
        if hasGuides && hasLength && entities.count >= 7 {
            for polygon in index.angledRegularPolygons(in: self) {
                let curves = try regularPolygonCurves(center: polygon.center, radius: polygon.radius,
                                                      sides: polygon.dimensions.edgeIDs.count, angle: polygon.angle,
                                                      baseline: polygon.baseline, clockwise: polygon.clockwise)
                for (i, curve) in zip(polygon.indices, curves) { result.entities[i].curve = curve }
            }
        }
        if hasRectangles {
            for box in index.angledRectangles(in: self) {
                let curves = try box.curves(in: self)
                for (i, curve) in zip(box.indices, curves) { result.entities[i].curve = curve }
            }
            if hasRadius {
                for rounded in index.angledRoundedRectangles(in: self) {
                    let box = rounded.frame, frame = try box.curves(in: self)
                    let curves = try roundedRectangleProfile(frame: frame, width: box.width, height: box.height,
                                                             radius: rounded.radius, bearing: box.baseline + box.angle,
                                                             clockwise: box.clockwise)
                    for (i, curve) in zip(box.indices, frame) { result.entities[i].curve = curve }
                    for (i, curve) in zip(rounded.indices, curves) { result.entities[i].curve = curve }
                }
            }
        }
        guard hasRadius else { return result }
        if hasReliefs {
            for box in index.relievedRectangles(in: self) {
                let curves = try relievedRectangleCurves(anchor: box.anchor, placement: box.placement, width: box.width,
                                                         height: box.height, radius: box.radius, bearing: box.bearing,
                                                         clockwise: box.clockwise, tBoneAxis: box.tBoneAxis)
                for (i, curve) in zip(box.indices, curves) { result.entities[i].curve = curve }
            }
        }
        if hasGuides {
            // A directed angle is periodic. Keep the authored winding when an edit
            // changes a short arc to a major arc or crosses the zero-angle seam.
            for arc in index.guidedArcs(in: self) {
                let curves = try guidedArcCurves(center: arc.center, pathRadius: arc.radius, startAngle: arc.bearing,
                                                  sweep: arc.sweep, baseline: arc.baseline, clockwise: arc.clockwise)
                for (index, curve) in zip(arc.indices, curves) { result.entities[index].curve = curve }
            }
            if entities.count >= 7 && constraints.contains(where: { $0.kind == .concentric }) {
                try index.seedArcSlots(in: &result)
            }
        }
        if hasAxisGuides {
            try index.seedShaftFlats(in: &result)
            for key in index.keyholes(in: self) {
                let curves = try keyholeCurves(center: key.center, radius: key.radius, width: key.width,
                                               centerDistance: key.centerDistance, normal: key.normal, clockwise: key.clockwise)
                for (i, curve) in zip(key.indices, curves.profile + curves.guides) { result.entities[i].curve = curve }
            }
        }
        if hasBelts {
            for belt in index.belts(in: self) {
                let curves = try beltCurves(center: belt.center, firstRadius: belt.firstRadius, secondRadius: belt.secondRadius,
                                            centerDistance: belt.distance, normal: belt.normal, clockwise: belt.clockwise)
                for (i, curve) in zip(belt.indices, curves.profile + [curves.guide]) { result.entities[i].curve = curve }
            }
        }
        if hasSplines {
            for shaft in index.splinedShafts(in: self) {
                let curves = try splinedShaftCurves(center: shaft.center, rootRadius: shaft.rootRadius, tipRadius: shaft.tipRadius,
                                                   width: shaft.width, teeth: shaft.dimensions.teeth,
                                                   angle: shaft.angle, baseline: shaft.baseline, clockwise: shaft.clockwise)
                for (i, curve) in zip(shaft.indices, curves.profile + curves.guides) { result.entities[i].curve = curve }
            }
        }
        if hasKeyways {
            // The side edges can reverse when an edit changes a seat into a
            // bore cutter. Keep the major arc, the original side and its winding.
            for key in index.keyways(in: self) {
                let curves = try keywayCurves(center: key.center, radius: key.radius, width: key.width,
                                              offset: key.offset, direction: key.direction, clockwise: key.clockwise)
                for (i, curve) in zip(key.indices, curves.profile + curves.guides) { result.entities[i].curve = curve }
            }
        }
        return result
    }
}

private struct AnalyticProfileRelations {
    let positions: [CADID: Int]
    let byFirst: [SketchRef?: [SketchConstraint]]

    init(_ draft: SketchDraft) {
        positions = Dictionary(uniqueKeysWithValues: draft.entities.indices.map { (draft.entities[$0].id, $0) })
        byFirst = Dictionary(grouping: draft.constraints, by: { $0.refs.first })
    }

    func relation(_ kind: SketchConstraint.Kind, _ refs: [SketchRef]) -> SketchConstraint? {
        byFirst[refs.first]?.first { $0.kind == kind && $0.refs == refs }
    }

    func mate(_ kind: SketchConstraint.Kind, _ ref: SketchRef, _ role: SketchRef.Role) -> CADID? {
        byFirst[ref]?.first { $0.kind == kind && $0.refs.count == 2 && $0.refs[1].role == role }?.refs[1].entityId
    }

    func baseline(_ base: SketchRef, in entities: [SketchEntity]) -> Double? {
        guard let id = base.entityId, let index = positions[id], case .line(let p, let q) = entities[index].curve else { return nil }
        if relation(.horizontal, [base]) != nil { return q.x > p.x ? 0 : .pi }
        if relation(.vertical, [base]) != nil { return q.y > p.y ? .pi / 2 : -.pi / 2 }
        return nil
    }

    struct AngledPolygon {
        let dimensions: SketchDraft.PolygonDimensions
        let indices: [Int]
        let center: Point2
        let radius, angle, baseline: Double
        let clockwise: Bool
    }

    /// Follow the directed boundary from the driven spoke. The signed angular
    /// steps distinguish a mirrored ring and survive reordering the ledger.
    func angledRegularPolygons(in draft: SketchDraft) -> [AngledPolygon] {
        var polygons = [AngledPolygon]()
        for anchor in draft.constraints where anchor.kind == .fixPoint && anchor.refs.count == 1 {
            let origin = anchor.refs[0]
            guard origin.role == .start, let firstID = origin.entityId, case .point(let center) = anchor.value,
                  let guideID = mate(.midpoint, origin, .entity),
                  let firstEdge = mate(.coincident, SketchRef(firstID, .end), .start) else { continue }
            let first = SketchRef(firstID, .entity), guide = SketchRef(guideID, .entity)
            guard let base = baseline(guide, in: draft.entities),
                  relation(.equalLength, [guide, first]) != nil,
                  let span = relation(.length, [first]), case .scalar(let radius) = span.value,
                  let bearing = relation(.angle, [guide, first]), case .scalar(let angle) = bearing.value else { continue }
            var spokeAt = [firstEdge: firstID]
            for link in byFirst[first] ?? [] where link.kind == .equalLength && link.refs.count == 2 {
                guard let spoke = link.refs[1].entityId, link.refs[1].role == .entity,
                      relation(.coincident, [origin, SketchRef(spoke, .start)]) != nil,
                      let edge = mate(.coincident, SketchRef(spoke, .end), .start) else { continue }
                spokeAt[edge] = spoke
            }
            let sides = spokeAt.count
            guard SketchDraft.polygonSideRange.contains(sides) else { continue }
            var edges = [CADID](), spokes = [CADID](), current = firstEdge, clockwise = false
            let step = 2 * Double.pi / Double(sides)
            for i in 0..<sides {
                guard let spoke = spokeAt.removeValue(forKey: current),
                      let next = mate(.coincident, SketchRef(current, .end), .start) else { break }
                if i > 0 {
                    guard case .scalar(let turn) = relation(.angle, [first, SketchRef(spoke, .entity)])?.value else { break }
                    if i == 1 { clockwise = turn > .pi }
                    let expected = clockwise ? 2 * .pi - Double(i) * step : Double(i) * step
                    guard abs(turn - expected) <= SketchSolver.angularTolerance else { break }
                }
                edges.append(current)
                spokes.append(spoke)
                current = next
            }
            guard edges.count == sides, current == firstEdge, spokes.first == firstID else { continue }
            let indices = (edges + spokes + [guideID]).compactMap { positions[$0] }
            guard Set(indices).count == 2 * sides + 1,
                  indices.prefix(sides).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.dropFirst(sides).allSatisfy({ draft.entities[$0].construction }),
                  indices.allSatisfy({ draft.entities[$0].curve.kind == .line &&
                      relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }) else { continue }
            let ids = SketchDraft.PolygonDimensions(anchor: anchor.id, radius: span.id, edgeIDs: edges, angle: bearing.id)
            polygons.append(AngledPolygon(dimensions: ids, indices: indices, center: center, radius: radius,
                                          angle: angle, baseline: base, clockwise: clockwise))
        }
        return polygons
    }

    struct AngledRectangle {
        let dimensions: SketchDraft.RectangleDimensions
        let indices: [Int]
        let anchor: Point2
        let placement: SketchDraft.RectanglePlacement
        let width, height, angle, baseline: Double
        let guideAlongWidth, clockwise: Bool

        func curves(in draft: SketchDraft) throws -> [Curve] {
            try draft.angledRectangleCurves(anchor: anchor, placement: placement, width: width, height: height,
                                             angle: angle, baseline: baseline, guideAlongWidth: guideAlongWidth,
                                             clockwise: clockwise)
        }
    }

    // Require all four directed joins, the diagonal and the shared guide
    // midpoint. A generic length or angle on a hand-drawn box is insufficient.
    func angledRectangles(in draft: SketchDraft, construction: Bool = false) -> [AngledRectangle] {
        func next(_ id: CADID) -> CADID? { mate(.coincident, SketchRef(id, .end), .start) }
        var boxes: [AngledRectangle] = []
        for bearing in draft.constraints where bearing.kind == .angle && bearing.refs.count == 2 {
            let guide = bearing.refs[0], first = bearing.refs[1]
            guard let base = guide.entityId, let a = first.entityId, let b = next(a), let c = next(b), let d = next(c), next(d) == a,
                  let baseline = baseline(guide, in: draft.entities), case .scalar(let angle) = bearing.value else { continue }
            let corner = SketchRef(a, .start), second = SketchRef(b, .entity)
            guard let diagonal = mate(.coincident, corner, .start),
                  relation(.coincident, [SketchRef(c, .start), SketchRef(diagonal, .end)]) != nil,
                  let point = draft.constraints.first(where: {
                      $0.kind == .midpoint && $0.refs.count == 2 && $0.refs[1] == guide
                  })?.refs.first, let center = point.entityId, point.role == .point,
                  relation(.midpoint, [point, SketchRef(diagonal, .entity)]) != nil,
                  relation(.parallel, [first, SketchRef(c, .entity)]) != nil,
                  relation(.parallel, [second, SketchRef(d, .entity)]) != nil,
                  relation(.perpendicular, [first, second]) != nil,
                  let span = relation(.length, [first]), case .scalar(let width) = span.value,
                  let rise = relation(.length, [second]), case .scalar(let height) = rise.value,
                  let fixed = relation(.fixPoint, [corner]) ?? relation(.fixPoint, [point]),
                  case .point(let anchor) = fixed.value else { continue }
            let alongWidth = relation(.equalLength, [guide, first]) != nil
            let ids = [a, b, c, d], indices = (ids + [base, diagonal, center]).compactMap { positions[$0] }
            guard alongWidth || relation(.equalLength, [guide, second]) != nil, Set(indices).count == 7,
                  indices.prefix(4).allSatisfy({ draft.entities[$0].construction == construction }),
                  indices.suffix(3).allSatisfy({ draft.entities[$0].construction }),
                  indices.prefix(6).allSatisfy({ draft.entities[$0].curve.kind == .line }),
                  draft.entities[indices[6]].curve.kind == .point,
                  indices.allSatisfy({ relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }),
                  case .line(let p, let q) = draft.entities[indices[0]].curve,
                  case .line(let r, let s) = draft.entities[indices[1]].curve else { continue }
            let u = q - p, v = s - r, cross = u.x * v.y - u.y * v.x
            guard cross != 0 else { continue }
            let dimensions = SketchDraft.RectangleDimensions(anchor: fixed.id, width: span.id, height: rise.id,
                                                             edgeIDs: ids, angle: bearing.id)
            boxes.append(AngledRectangle(dimensions: dimensions, indices: indices, anchor: anchor,
                                         placement: fixed.refs[0] == corner ? .lowerLeft : .center,
                                         width: width, height: height, angle: angle, baseline: baseline,
                                         guideAlongWidth: alongWidth, clockwise: cross < 0))
        }
        return boxes
    }

    struct RelievedRectangle {
        let dimensions: SketchDraft.RoundedRectangleDimensions
        let indices: [Int]
        let placement: SketchDraft.RectanglePlacement
        let anchor: Point2
        let width, height, radius, bearing: Double
        let clockwise: Bool
        let tBoneAxis: SketchDraft.SlotAxis?
    }

    func relievedRectangles(in draft: SketchDraft) -> [RelievedRectangle] {
        var boxes: [RelievedRectangle] = []
        for size in draft.constraints where size.kind == .radius && size.refs.count == 1 {
            guard let first = size.refs[0].entityId, case .scalar(let radius) = size.value else { continue }
            // T-bone reliefs align their diameters with a wall. Diagonal
            // dogbones use two construction legs at each nominal corner.
            let diameter = [SketchRef(first, .center), SketchRef(first, .start)]
            let alongX = relation(.horizontalAlignment, diameter) != nil
            let tBone = alongX || relation(.verticalAlignment, diameter) != nil
            var profile: [CADID] = [], legs: [CADID] = [], arc = first
            for _ in 0..<4 {
                guard let side = mate(.coincident, SketchRef(arc, .end), .start),
                      let next = mate(.coincident, SketchRef(side, .end), .start) else { break }
                if !tBone {
                    guard let a = mate(.coincident, SketchRef(arc, .start), .end),
                          let b = mate(.coincident, SketchRef(arc, .end), .end) else { break }
                    legs += [a, b]
                }
                profile += [arc, side]
                arc = next
            }
            guard arc == first, profile.count == 8 else { continue }
            let bottom = profile.removeLast()
            profile.insert(bottom, at: 0)
            let vertical = relation(.vertical, [SketchRef(bottom, .entity)]) != nil
            let axis: SketchDraft.SlotAxis? = tBone ? (alongX == vertical ? .horizontal : .vertical) : nil
            let corners = SketchDraft.reliefCorners(profile, legs, tBoneAxis: axis)
            let origin = corners[0]
            guard let bearing = baseline(SketchRef(bottom, .entity), in: draft.entities),
                  let span = relation(.distance, [origin, corners[1]]), case .scalar(let width) = span.value,
                  let rise = relation(.distance, [origin, corners[3]]), case .scalar(let height) = rise.value else { continue }
            let placement: SketchDraft.RectanglePlacement
            var reference = origin
            if let diagonal = mate(.coincident, origin, .start),
               relation(.coincident, [corners[2], SketchRef(diagonal, .end)]) != nil {
                placement = .center
                reference = SketchRef(diagonal, .entity)
                legs.append(diagonal)
            } else {
                placement = .lowerLeft
            }
            let indices = (profile + legs).compactMap { positions[$0] }
            guard let fixed = relation(.fixPoint, [reference]), case .point(let anchor) = fixed.value,
                  Set(indices).count == 8 + legs.count,
                  indices.prefix(8).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.dropFirst(8).allSatisfy({ draft.entities[$0].construction && draft.entities[$0].curve.kind == .line }),
                  indices.allSatisfy({ relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }),
                  case .arc(_, _, _, let sweep) = draft.entities[indices[1]].curve else { continue }
            let turn = sweep < 0 ? -Double.pi : Double.pi
            let links = axis.map { SketchDraft.tBoneLinks(profile, axis: $0, vertical: vertical) }
                ?? SketchDraft.dogboneLinks(profile, legs, vertical: vertical)
            guard links.allSatisfy({ relation($0.0, $0.1) != nil }), profile.indices.allSatisfy({ i in
                let curve = draft.entities[indices[i]].curve
                if i.isMultiple(of: 2) { return curve.kind == .line }
                guard case .arc(_, _, _, let angle) = curve else { return false }
                return abs(angle - turn) <= SketchSolver.angularTolerance
            }) else { continue }
            let dimensions = SketchDraft.RoundedRectangleDimensions(anchor: fixed.id, width: span.id, height: rise.id,
                                                                    radius: size.id, edgeIDs: profile, angle: nil)
            boxes.append(RelievedRectangle(dimensions: dimensions, indices: indices, placement: placement, anchor: anchor,
                                           width: width, height: height, radius: radius, bearing: bearing, clockwise: sweep < 0,
                                           tBoneAxis: axis))
        }
        return boxes
    }

    struct AngledRoundedRectangle {
        let dimensions: SketchDraft.RoundedRectangleDimensions
        let frame: AngledRectangle
        let indices: [Int]
        let radius: Double
    }

    func angledRoundedRectangles(in draft: SketchDraft) -> [AngledRoundedRectangle] {
        var boxes: [AngledRoundedRectangle] = []
        for frame in angledRectangles(in: draft, construction: true) {
            let guides = frame.dimensions.edgeIDs.map { SketchRef($0, .entity) }
            let edges = guides.compactMap { guide in
                draft.constraints.first {
                    $0.kind == .pointOnCurve && $0.refs.count == 2 && $0.refs[1] == guide && $0.refs[0].role == .start
                }?.refs[0].entityId
            }
            guard edges.count == 4 else { continue }
            let corners = edges.compactMap { mate(.coincident, SketchRef($0, .end), .start) }
            guard corners.count == 4 else { continue }
            let first = SketchRef(corners[0], .entity)
            let ids = zip(edges, corners).flatMap { [$0.0, $0.1] }, indices = ids.compactMap { positions[$0] }
            guard Set(indices).count == 8, indices.allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.allSatisfy({ relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }),
                  let size = relation(.radius, [first]), case .scalar(let radius) = size.value else { continue }
            // Require a complete tangent loop joined to every guide before
            // moving a profile. A detached or hand-edited fillet stays free.
            let quarter = frame.clockwise ? -Double.pi / 2 : Double.pi / 2
            guard edges.indices.allSatisfy({ i in
                guard draft.entities[indices[2 * i]].curve.kind == .line,
                      case .arc(_, _, _, let turn) = draft.entities[indices[2 * i + 1]].curve,
                      abs(turn - quarter) <= SketchSolver.angularTolerance,
                      relation(.parallel, [SketchRef(edges[i], .entity), guides[i]]) != nil else { return false }
                return i == 0 || relation(.equalRadius, [first, SketchRef(corners[i], .entity)]) != nil
            }), ids.indices.allSatisfy({ i in
                let pair = [SketchRef(ids[i], .end), SketchRef(ids[(i + 1) % 8], .start)]
                return relation(.coincident, pair) != nil && relation(.tangentAtJoin, pair) != nil
            }) else { continue }
            let box = frame.dimensions
            let dimensions = SketchDraft.RoundedRectangleDimensions(anchor: box.anchor, width: box.width, height: box.height,
                                                                    radius: size.id, edgeIDs: ids, angle: box.angle)
            boxes.append(AngledRoundedRectangle(dimensions: dimensions, frame: frame, indices: indices, radius: radius))
        }
        return boxes
    }

    struct GuidedArc {
        let dimensions: SketchDraft.ArcDimensions
        let indices: [Int]
        let center: Point2
        let radius, bearing, sweep, baseline: Double
        let clockwise: Bool
    }

    func guidedArcs(in draft: SketchDraft) -> [GuidedArc] {
        var arcs: [GuidedArc] = []
        for bearing in draft.constraints where bearing.kind == .angle && bearing.refs.count == 2 {
            let base = bearing.refs[0], first = bearing.refs[1]
            guard let a = base.entityId, let b = first.entityId,
                  let arc = mate(.coincident, SketchRef(b, .end), .start),
                  let c = mate(.angle, first, .entity),
                  let baseline = baseline(base, in: draft.entities) else { continue }
            let origin = SketchRef(arc, .center)
            let indices = [arc, a, b, c].compactMap { positions[$0] }
            guard Set(indices).count == 4, case .arc(_, _, _, let priorTurn) = draft.entities[indices[0]].curve,
                  indices.dropFirst().allSatisfy({ draft.entities[$0].construction && draft.entities[$0].curve.kind == .line }),
                  indices.allSatisfy({ relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }),
                  relation(.equalLength, [base, first]) != nil,
                  relation(.midpoint, [origin, base]) != nil,
                  relation(.coincident, [origin, SketchRef(b, .start)]) != nil,
                  relation(.coincident, [origin, SketchRef(c, .start)]) != nil,
                  relation(.coincident, [SketchRef(c, .end), SketchRef(arc, .end)]) != nil,
                  let anchor = relation(.fixPoint, [origin]), case .point(let center) = anchor.value,
                  let size = relation(.radius, [SketchRef(arc, .entity)]), case .scalar(let radius) = size.value,
                  let turn = relation(.angle, [first, SketchRef(c, .entity)]), case .scalar(let sweep) = turn.value,
                  case .scalar(let startAngle) = bearing.value else { continue }
            let dimensions = SketchDraft.ArcDimensions(arc: arc, anchor: anchor.id, radius: size.id,
                                                       startAngle: bearing.id, sweep: turn.id)
            arcs.append(GuidedArc(dimensions: dimensions, indices: indices, center: center, radius: radius,
                                  bearing: startAngle, sweep: sweep, baseline: baseline, clockwise: priorTurn < 0))
        }
        return arcs
    }

    // A centered reference line follows the width dimension and retains
    // its signed direction through a rotation or reflection.
    func indexedAngle(in draft: SketchDraft, origin: SketchRef, width: SketchRef, driven: SketchRef,
                      excluding indices: [Int]) -> (index: Int, baseline: Double, angle: Double, id: CADID)? {
        guard let axisID = mate(.midpoint, origin, .entity),
              let i = positions[axisID], !indices.contains(i), draft.entities[i].construction else { return nil }
        let axis = SketchRef(axisID, .entity)
        guard let direction = baseline(axis, in: draft.entities),
              relation(.lockCurve, [axis]) == nil,
              relation(.equalLength, [axis, width]) != nil,
              let bearing = relation(.angle, [axis, driven]),
              case .scalar(let value) = bearing.value else { return nil }
        return (i, direction, value, bearing.id)
    }

    struct SplinedShaft {
        let dimensions: SketchDraft.SplinedShaftDimensions
        let indices: [Int]
        let center: Point2
        let rootRadius, tipRadius, width, baseline: Double
        let angle: Double?
        let clockwise: Bool
    }

    func splinedShafts(in draft: SketchDraft) -> [SplinedShaft] {
        let teethRange = SketchDraft.splinedShaftTeethRange
        var shafts: [SplinedShaft] = []
        for anchor in draft.constraints where anchor.kind == .fixPoint && anchor.refs.count == 1 {
            guard anchor.refs[0].role == .center, let firstTip = anchor.refs[0].entityId,
                  case .point(let center) = anchor.value,
                  let tip = relation(.radius, [SketchRef(firstTip, .entity)]), case .scalar(let tipRadius) = tip.value,
                  let firstGuide = mate(.coincident, SketchRef(firstTip, .start), .start),
                  let span = relation(.length, [SketchRef(firstGuide, .entity)]), case .scalar(let width) = span.value else { continue }
            // Walk the directed profile, starting with the first tip and
            // ending with its outward flank, regardless of ledger order.
            var profile: [CADID] = [], current = firstTip
            repeat {
                profile.append(current)
                guard let next = mate(.coincident, SketchRef(current, .end), .start) else { break }
                current = next
            } while current != firstTip && profile.count < 4 * teethRange.upperBound
            let teeth = profile.count / 4
            guard teethRange.contains(teeth), profile.count == teeth * 4, current == firstTip else { continue }
            let outward = profile.removeLast()
            profile.insert(outward, at: 0)
            let guides = stride(from: 1, to: profile.count, by: 2).compactMap {
                mate(.coincident, SketchRef(profile[$0], .start), .start)
            }
            var indices = (profile + guides).compactMap { positions[$0] }
            guard guides.count == 2 * teeth, Set(indices).count == 6 * teeth,
                  let root = relation(.radius, [SketchRef(profile[3], .entity)]), case .scalar(let rootRadius) = root.value,
                  case .arc(_, _, _, let turn) = draft.entities[indices[1]].curve,
                  indices.allSatisfy({ relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }) else { continue }
            let pitch = 2 * Double.pi / Double(teeth)
            guard profile.indices.allSatisfy({ i in
                let entity = draft.entities[indices[i]]
                guard entity.contributesToProfile else { return false }
                if i.isMultiple(of: 2) { return entity.curve.kind == .line }
                guard case .arc(_, _, _, let sweep) = entity.curve else { return false }
                return sweep.sign == turn.sign && abs(sweep) < pitch
            }), indices.suffix(guides.count).allSatisfy({
                draft.entities[$0].construction && draft.entities[$0].curve.kind == .line
            }) else { continue }
            let links = SketchDraft.splineLinks(profile, guides)
            guard links.allSatisfy({ relation($0.0, $0.1) != nil }) else { continue }
            let base: Double
            var angle: Double?, angleID: CADID?
            if let chord = baseline(span.refs[0], in: draft.entities) {
                // Original shafts fix the first tip chord directly.
                base = chord - (turn < 0 ? -.pi / 2 : .pi / 2)
            } else {
                guard let bearing = indexedAngle(in: draft, origin: anchor.refs[0], width: span.refs[0],
                                                 driven: SketchRef(outward, .entity), excluding: indices) else { continue }
                indices.append(bearing.index)
                base = bearing.baseline
                angle = bearing.angle
                angleID = bearing.id
            }
            let dimensions = SketchDraft.SplinedShaftDimensions(anchor: anchor.id, rootRadius: root.id, tipRadius: tip.id,
                                                                width: span.id, teeth: teeth, angle: angleID)
            shafts.append(SplinedShaft(dimensions: dimensions, indices: indices, center: center, rootRadius: rootRadius,
                                       tipRadius: tipRadius, width: width, baseline: base, angle: angle, clockwise: turn < 0))
        }
        return shafts
    }

    struct Keyway {
        let dimensions: SketchDraft.KeywayDimensions
        let indices: [Int]
        let center: Point2
        let direction: SketchDraft.KeywayDirection
        let radius, width, offset: Double
        let clockwise: Bool
    }

    func keyways(in draft: SketchDraft) -> [Keyway] {
        func next(_ id: CADID) -> CADID? { mate(.coincident, SketchRef(id, .end), .start) }
        var keys: [Keyway] = []
        for size in draft.constraints where size.kind == .radius && size.refs.count == 1 {
            guard let arc = size.refs[0].entityId, case .scalar(let radius) = size.value,
                  let first = next(arc), let flat = next(first), let last = next(flat), next(last) == arc else { continue }
            let origin = SketchRef(arc, .center)
            guard let guide = mate(.coincident, origin, .start),
                  relation(.midpoint, [SketchRef(guide, .end), SketchRef(flat, .entity)]) != nil,
                  let anchor = relation(.fixPoint, [origin]), case .point(let center) = anchor.value,
                  let span = relation(.length, [SketchRef(flat, .entity)]), case .scalar(let width) = span.value,
                  let reach = relation(.length, [SketchRef(guide, .entity)]), case .scalar(let offset) = reach.value else { continue }
            var indices = [first, flat, last, arc, guide].compactMap { positions[$0] }
            guard Set(indices).count == 5, indices.prefix(4).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.prefix(3).allSatisfy({ draft.entities[$0].curve.kind == .line }),
                  indices.allSatisfy({ relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }),
                  case .arc(_, _, let start, let turn) = draft.entities[indices[3]].curve, abs(turn) > .pi,
                  draft.entities[indices[4]].construction, case .line(let a, let b) = draft.entities[indices[4]].curve else { continue }
            // Compare the existing guide and arc before applying any angle
            // edit. Reject only the branch with a notch past the center.
            let middle = start + turn / 2
            guard simd_dot(Point2(cos(middle), sin(middle)), b - a) < 0 else { continue }
            let direction: SketchDraft.KeywayDirection
            var angleID: CADID?
            if let axis = baseline(reach.refs[0], in: draft.entities) {
                let vertical = relation(.vertical, reach.refs) != nil
                let kind: SketchConstraint.Kind = vertical ? .vertical : .horizontal
                guard relation(vertical ? .horizontal : .vertical, span.refs) != nil,
                      relation(kind, [SketchRef(first, .entity)]) != nil,
                      relation(kind, [SketchRef(last, .entity)]) != nil else { continue }
                direction = .fixed(SketchRotation(angle: axis, pivot: .zero).x)
            } else {
                let radial = reach.refs[0]
                guard relation(.parallel, [radial, SketchRef(first, .entity)]) != nil,
                      relation(.parallel, [radial, SketchRef(last, .entity)]) != nil,
                      relation(.perpendicular, [radial, span.refs[0]]) != nil,
                      let bearing = indexedAngle(in: draft, origin: origin, width: span.refs[0],
                                                 driven: radial, excluding: indices) else { continue }
                indices.append(bearing.index)
                direction = .angled(bearing.angle, baseline: bearing.baseline)
                angleID = bearing.id
            }
            let ids = SketchDraft.KeywayDimensions(anchor: anchor.id, radius: size.id, width: span.id,
                                                   offset: reach.id, angle: angleID)
            keys.append(Keyway(dimensions: ids, indices: indices, center: center, direction: direction,
                               radius: radius, width: width, offset: offset, clockwise: turn < 0))
        }
        return keys
    }

    struct Belt {
        let dimensions: SketchDraft.BeltDimensions
        let indices: [Int]
        let center, normal: Point2
        let firstRadius, secondRadius, distance: Double
        let clockwise: Bool
    }

    /// Equal-sized pulleys look like a slot. Require independently driven
    /// radii and all four tangent joins to preserve the belt's edit behavior.
    func belts(in draft: SketchDraft) -> [Belt] {
        func next(_ id: CADID) -> CADID? {
            let end = SketchRef(id, .end)
            guard let next = mate(.coincident, end, .start),
                  relation(.tangentAtJoin, [end, SketchRef(next, .start)]) != nil else { return nil }
            return next
        }
        var belts = [Belt]()
        for anchor in draft.constraints where anchor.kind == .fixPoint && anchor.refs.count == 1 {
            let origin = anchor.refs[0]
            guard origin.role == .center, let first = origin.entityId, case .point(let center) = anchor.value,
                  let guide = mate(.coincident, origin, .start),
                  let axis = baseline(SketchRef(guide, .entity), in: draft.entities),
                  let out = next(first), let second = next(out), let back = next(second), next(back) == first,
                  relation(.coincident, [SketchRef(second, .center), SketchRef(guide, .end)]) != nil,
                  let reach = relation(.length, [SketchRef(guide, .entity)]), case .scalar(let distance) = reach.value,
                  let a = relation(.radius, [SketchRef(first, .entity)]), case .scalar(let firstRadius) = a.value,
                  let b = relation(.radius, [SketchRef(second, .entity)]), case .scalar(let secondRadius) = b.value else { continue }
            let indices = [out, second, back, first, guide].compactMap { positions[$0] }
            guard Set(indices).count == 5, draft.entities[indices[4]].construction,
                  indices.prefix(4).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.allSatisfy({ relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }),
                  draft.entities[indices[0]].curve.kind == .line, draft.entities[indices[2]].curve.kind == .line,
                  case .arc(_, _, let start, let turn) = draft.entities[indices[3]].curve,
                  case .arc(_, _, let farStart, let farTurn) = draft.entities[indices[1]].curve,
                  turn.sign == farTurn.sign, cos(start + turn / 2 - axis) < 0,
                  cos(farStart + farTurn / 2 - axis) > 0 else { continue }
            let ids = SketchDraft.BeltDimensions(anchor: anchor.id, firstRadius: a.id, secondRadius: b.id, centerDistance: reach.id)
            belts.append(Belt(dimensions: ids, indices: indices, center: center, normal: SketchRotation(angle: axis, pivot: .zero).x,
                              firstRadius: firstRadius, secondRadius: secondRadius, distance: distance, clockwise: turn < 0))
        }
        return belts
    }

    struct Keyhole {
        let dimensions: SketchDraft.KeyholeDimensions
        let indices: [Int]
        let center, normal: Point2
        let radius, width, centerDistance: Double
        let clockwise: Bool
    }

    func keyholes(in draft: SketchDraft) -> [Keyhole] {
        func next(_ id: CADID) -> CADID? { mate(.coincident, SketchRef(id, .end), .start) }
        var keys: [Keyhole] = []
        for size in draft.constraints where size.kind == .radius && size.refs.count == 1 {
            guard let head = size.refs[0].entityId, case .scalar(let radius) = size.value,
                  let first = next(head), let cap = next(first), let last = next(cap), next(last) == head else { continue }
            let origin = SketchRef(head, .center), end = SketchRef(cap, .center)
            guard let guide = mate(.coincident, origin, .start),
                  relation(.coincident, [end, SketchRef(guide, .end)]) != nil,
                  let diameter = mate(.coincident, SketchRef(cap, .start), .start),
                  relation(.coincident, [SketchRef(cap, .end), SketchRef(diameter, .end)]) != nil,
                  let anchor = relation(.fixPoint, [origin]), case .point(let center) = anchor.value,
                  let span = relation(.length, [SketchRef(diameter, .entity)]), case .scalar(let width) = span.value,
                  let reach = relation(.length, [SketchRef(guide, .entity)]), case .scalar(let distance) = reach.value else { continue }
            let indices = [first, cap, last, head, guide, diameter].compactMap { positions[$0] }
            guard Set(indices).count == 6, indices.prefix(4).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.suffix(2).allSatisfy({ draft.entities[$0].construction }),
                  indices.allSatisfy({ relation(.lockCurve, [draft.entities[$0].wholeReference]) == nil }),
                  draft.entities[indices[0]].curve.kind == .line, draft.entities[indices[2]].curve.kind == .line,
                  draft.entities[indices[5]].curve.kind == .line,
                  case .line(let a, let b) = draft.entities[indices[4]].curve,
                  case .arc(_, _, let start, let turn) = draft.entities[indices[3]].curve, abs(turn) > .pi,
                  case .arc(_, _, _, let sweep) = draft.entities[indices[1]].curve, sweep.sign == turn.sign else { continue }
            let vertical = relation(.vertical, reach.refs) != nil
            let axis: SketchConstraint.Kind = vertical ? .vertical : .horizontal
            guard relation(axis, reach.refs) != nil, relation(vertical ? .horizontal : .vertical, span.refs) != nil,
                  relation(axis, [SketchRef(first, .entity)]) != nil, relation(axis, [SketchRef(last, .entity)]) != nil,
                  relation(vertical ? .horizontalAlignment : .verticalAlignment, [end, SketchRef(cap, .start)]) != nil else { continue }
            let normal = vertical ? Point2(0, b.y > a.y ? 1 : -1) : Point2(b.x > a.x ? 1 : -1, 0)
            let middle = start + turn / 2
            guard simd_dot(Point2(cos(middle), sin(middle)), normal) < 0 else { continue }
            let ids = SketchDraft.KeyholeDimensions(anchor: anchor.id, radius: size.id, width: span.id, centerDistance: reach.id)
            keys.append(Keyhole(dimensions: ids, indices: indices, center: center, normal: normal,
                                radius: radius, width: width, centerDistance: distance, clockwise: turn < 0))
        }
        return keys
    }

    /// A shallow flat has two nearly coincident arc endpoints. Preserve the
    /// side and winding when moving that chord far across the circular section.
    func seedShaftFlats(in draft: inout SketchDraft) throws {
        func next(_ id: CADID) -> CADID? { mate(.coincident, SketchRef(id, .end), .start) }
        for length in draft.constraints where length.kind == .length && length.refs.count == 1 {
            guard let guide = length.refs[0].entityId, let index = positions[guide],
                  draft.entities[index].construction, case .line(let p, let q) = draft.entities[index].curve,
                  case .scalar(let offset) = length.value else { continue }
            let horizontal = relation(.vertical, length.refs) != nil
            let alignment: SketchConstraint.Kind = horizontal ? .horizontalAlignment : .verticalAlignment
            let normal = horizontal ? Point2(0, q.y > p.y ? 1 : -1) : Point2(q.x > p.x ? 1 : -1, 0)
            guard let chord = mate(alignment, SketchRef(guide, .end), .start),
                  let arc = next(chord), let arcIndex = positions[arc], let following = next(arc),
                  case .arc(_, _, _, let turn) = draft.entities[arcIndex].curve,
                  case .scalar(let radius) = relation(.radius, [SketchRef(arc, .entity)])?.value else { continue }
            let origin = SketchRef(arc, .center)
            guard case .point(let center) = relation(.fixPoint, [origin])?.value else { continue }
            func linked(_ spoke: CADID, _ line: CADID) -> Bool {
                guard let s = positions[spoke], let l = positions[line],
                      draft.entities[s].construction, draft.entities[s].curve.kind == .line,
                      draft.entities[l].curve.kind == .line else { return false }
                return relation(.coincident, [origin, SketchRef(spoke, .start)]) != nil
                    && relation(horizontal ? .vertical : .horizontal, [SketchRef(spoke, .entity)]) != nil
                    && relation(horizontal ? .horizontal : .vertical, [SketchRef(line, .entity)]) != nil
                    && relation(alignment, [SketchRef(spoke, .end), SketchRef(line, .start)]) != nil
            }
            guard linked(guide, chord) else { continue }
            var loop = [chord, arc], guides = [guide]
            if following == chord {
                // The complementary minor arc is a circular segment with
                // the same constraints. It must remain a segment.
                guard abs(turn) > .pi else { continue }
            } else {
                guard let opposite = mate(.equalLength, SketchRef(guide, .entity), .entity),
                      linked(opposite, following), let otherArc = next(following), next(otherArc) == chord,
                      let otherIndex = positions[otherArc], case .arc(_, _, _, let otherTurn) = draft.entities[otherIndex].curve,
                      abs(turn) < .pi, abs(otherTurn) < .pi, otherTurn.sign == turn.sign,
                      let oppositeIndex = positions[opposite], case .line(let u, let v) = draft.entities[oppositeIndex].curve,
                      simd_dot(v - u, normal) < 0 else { continue }
                let pair = [SketchRef(arc, .entity), SketchRef(otherArc, .entity)]
                guard relation(.equalRadius, pair) != nil, relation(.concentric, pair) != nil else { continue }
                loop += [following, otherArc]
                guides.append(opposite)
            }
            let ids = loop + guides
            guard Set(ids).count == ids.count, ids.allSatisfy({ relation(.lockCurve, [SketchRef($0, .entity)]) == nil }) else { continue }
            let curves = try draft.shaftCurves(center: center, radius: radius, flatOffset: offset,
                                               normal: normal, doubleFlat: guides.count == 2, clockwise: turn < 0)
            for (id, curve) in zip(ids, curves.profile + curves.guides) {
                if let i = positions[id] { draft.entities[i].curve = curve }
            }
        }
    }

    /// A large angle edit can carry a tangent arc through the 0° seam and
    /// switch a numerical solve to the complementary arc. Seed only the intact
    /// slot linkage, then let the normal equations check all constraints and rank.
    func seedArcSlots(in result: inout SketchDraft) throws {
        let entities = result.entities
        for bearing in result.constraints where bearing.kind == .angle && bearing.refs.count == 2 {
            let base = bearing.refs[0], first = bearing.refs[1]
            guard let a = base.entityId, let b = first.entityId, let baseline = baseline(base, in: entities),
                  relation(.equalLength, [base, first]) != nil,
                  let c = mate(.angle, first, .entity) else { continue }
            let origin = SketchRef(b, .start)
            guard relation(.midpoint, [origin, base]) != nil,
                  relation(.coincident, [origin, SketchRef(c, .start)]) != nil,
                  case .point(let center) = relation(.fixPoint, [origin])?.value,
                  case .scalar(let pathRadius) = relation(.length, [first])?.value,
                  case .scalar(let startAngle) = bearing.value,
                  case .scalar(let sweep) = relation(.angle, [first, SketchRef(c, .entity)])?.value,
                  let outer = mate(.coincident, origin, .center),
                  let inner = mate(.concentric, SketchRef(outer, .entity), .entity),
                  let near = mate(.coincident, SketchRef(b, .end), .center),
                  let far = mate(.coincident, SketchRef(c, .end), .center),
                  case .scalar(let radius) = relation(.radius, [SketchRef(near, .entity)])?.value else { continue }
            let loop = [outer, far, inner, near]
            let indices = (loop + [a, b, c]).compactMap { positions[$0] }
            guard Set(indices).count == 7,
                  case .arc(_, _, _, let priorTurn) = entities[indices[0]].curve,
                  indices.suffix(3).allSatisfy({ entities[$0].construction && entities[$0].curve.kind == .line }),
                  indices.allSatisfy({ relation(.lockCurve, [entities[$0].wholeReference]) == nil }),
                  loop.indices.allSatisfy({ i in
                      guard case .arc(_, _, _, let turn) = entities[indices[i]].curve,
                            (turn.sign != priorTurn.sign) == (i == 2) else { return false }
                      let join = [SketchRef(loop[i], .end), SketchRef(loop[(i + 1) % loop.count], .start)]
                      return relation(.coincident, join) != nil && relation(.tangentAtJoin, join) != nil
                  }) else { continue }
            let curves = try result.guidedArcCurves(center: center, pathRadius: pathRadius, slotRadius: radius,
                                                   startAngle: startAngle, sweep: sweep, baseline: baseline, clockwise: priorTurn < 0)
            for (index, curve) in zip(indices, curves) { result.entities[index].curve = curve }
        }
    }
}

private struct Equations {
    let draft: SketchDraft
    let scale: Double
    let variables: [Double], steps: [Double]
    let positions: [CADID: Int], offsets: [Int]
    private let topology: ConstraintTopology
    private var freeDiagonalAxes: [Int: Int] = [:]
    private var alternateEnclosures: [CADID: Bool] = [:]
    var preservesLineTangencySide = true

    var hasLineTangency: Bool { topology.hasLineTangency }

    init(_ draft: SketchDraft) {
        self.draft = draft
        let coordinates = draft.entities.flatMap { entity -> [Point2] in
            if case .spline(let a, let b, let c, let d) = entity.curve { return [a, b, c, d] }
            return entity.curve.points
        }
        if let head = coordinates.first {
            scale = max(1, simd_length(coordinates.reduce(head, simd_max) - coordinates.reduce(head, simd_min)))
        } else {
            scale = 1
        }
        var data: [Double] = [], steps: [Double] = [], offsets: [Int] = [], positions: [CADID: Int] = [:]
        for (index, entity) in draft.entities.enumerated() {
            positions[entity.id] = index
            offsets.append(data.count)
            switch entity.curve {
            case .point(let location):
                data += [location.x / scale, location.y / scale]
                steps += [1e-7, 1e-7]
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
                for point in [a, b, c, d] { data += [point.x / scale, point.y / scale] }
                steps += Array(repeating: min(1e-7, simd_distance(a, d) / scale * 1e-4), count: 8)
            }
        }
        variables = data; self.steps = steps; self.positions = positions; self.offsets = offsets
        topology = ConstraintTopology(draft, positions: positions)
    }

    private func knownTangentRadii(_ first: SketchRef, _ second: SketchRef) -> (Double, Double)? {
        guard let firstID = first.entityId, let secondID = second.entityId,
              let a = topology.tangentRadii[firstID], let b = topology.tangentRadii[secondID] else { return nil }
        return (a, b)
    }

    func withDrivenRadii(_ values: [Double]) -> [Double] {
        var result = values
        for (id, radius) in topology.drivenRadii {
            guard let index = positions[id], draft.entities[index].curve.radius != nil else { continue }
            let offset = offsets[index] + 2, scaled = radius / scale
            if result[offset] != scaled { result[offset] = scaled }
        }
        return result
    }

    func withSolvedLimits(_ values: [Double]) -> [Double] {
        var result = withDrivenRadii(values)
        let limit = draft.coordinateSpace.coordinateLimit / scale, tolerance = SketchSolver.linearTolerance / scale
        for index in draft.entities.indices {
            let start = offsets[index]
            let count = switch draft.entities[index].curve.kind { case .line: 4; case .point, .circle, .arc: 2; case .spline: 8 }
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
        guard !topology.lockedCurves.isEmpty else { return values }
        var result = values
        for id in topology.lockedCurves {
            guard let entity = positions[id] else { continue }
            let range = variableRange(for: entity)
            if !result[range].elementsEqual(variables[range]) { result.replaceSubrange(range, with: variables[range]) }
        }
        return result
    }

    func seededCurveIncidences(from values: [Double]) -> [Double]? {
        guard !topology.pointOnCurveIndices.isEmpty else { return nil }
        let sketch = unpack(values)
        var seeded = values
        func move(_ ref: SketchRef, to destination: Point2) -> Bool {
            guard draft.coordinateSpace.contains(destination), let id = ref.entityId, let index = positions[id],
                  !reachable(from: ref, through: topology.centerLinks).contains(where: { topology.fixedPoints[$0] != nil })
            else { return false }
            if ref.role == .center {
                let offset = offsets[index], p = destination / scale
                seeded[offset] = p.x; seeded[offset + 1] = p.y
                return true
            }
            return seedDraggedPoint(SketchSolver.Drag(ref, to: destination), into: &seeded)
        }
        for index in topology.pointOnCurveIndices {
            let refs = draft.constraints[index].refs
            guard let p = sketch.point(refs[0]), let id = refs[1].entityId, let curveIndex = positions[id] else { continue }
            let curve = sketch.entities[curveIndex].curve
            guard let center = curve.point(.center), let radius = curve.radius else { continue }
            let delta = p - center, atCenter = simd_length(delta) <= 1e-10
            let seedBearing: Double
            switch curve {
            case .arc(_, _, let start, let sweep):
                let middle = start + sweep / 2
                let fromMiddle = (atan2(delta.y, delta.x) - middle).remainder(dividingBy: 2 * .pi)
                if atCenter {
                    seedBearing = middle
                } else {
                    // Opposite the middle of the arc, both endpoints are equally close.
                    guard abs(abs(fromMiddle) - .pi) <= 1e-8 else { continue }
                    seedBearing = middle + (fromMiddle < 0 ? -1 : 1) * abs(sweep) / 2
                }
            case .circle:
                guard atCenter else { continue }
                seedBearing = 0
            default: continue
            }
            // A radial constraint has no central-difference gradient at its center.
            let destination = center + radius * Point2(cos(seedBearing), sin(seedBearing))
            if !move(refs[0], to: destination) {
                _ = move(SketchRef(id, .center), to: center - (destination - p))
            }
        }
        return seeded == values ? nil : seeded
    }

    func seededArcJoints(from values: [Double]) -> [Double]? {
        guard !topology.drivenRadii.isEmpty else { return nil }
        let seeded = unpack(values)
        var result = values
        func moveLineEnd(_ line: SketchRef, to arc: SketchRef) {
            guard arc.role == .start || arc.role == .end,
                  let arcID = arc.entityId, let arcIndex = positions[arcID],
                  case .arc(_, let prior, _, _) = draft.entities[arcIndex].curve,
                  let driven = topology.drivenRadii[arcID], driven != prior,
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
        guard !topology.distanceIndices.isEmpty, topology.lineLengths.count >= 2, !topology.lineAxes.isEmpty else { return nil }
        func lineEnds(in group: Set<SketchRef>) -> [SketchRef] {
            group.compactMap { ref in lineEndpointOffset(ref).map { (ref, $0) } }.sorted { $0.1 < $1.1 }.map(\.0)
        }
        var result = values
        for index in topology.distanceIndices {
            let constraint = draft.constraints[index]
            guard case .scalar(let target) = constraint.value,
                  SketchConstraint.linearDimensionRange.contains(target) else { continue }
            let first = constraint.refs[0], second = constraint.refs[1]
            for (pin, tip) in [(first, second), (second, first)] {
                let pinned = reachable(from: pin, through: topology.linkageLinks)
                let moving = reachable(from: tip, through: topology.linkageLinks)
                let fixed = Set(pinned.compactMap { topology.fixedPoints[$0] })
                guard fixed.count == 1, let anchor = fixed.first, !moving.contains(where: { topology.fixedPoints[$0] != nil }),
                      let priorTip = draft.point(tip),
                      abs(simd_distance(anchor, priorTip) - target) > 8 * max(target.ulp, anchor.x.ulp, anchor.y.ulp)
                else { continue }
                let tipEnds = lineEnds(in: moving)
                for base in lineEnds(in: pinned) {
                    guard let id = base.entityId, let a = topology.lineLengths[id], let axis = topology.lineAxes[id] else { continue }
                    let baseJoint = SketchRef(id, base.role == .start ? .end : .start)
                    guard let priorJoint = draft.point(baseJoint) else { continue }
                    let joined = reachable(from: baseJoint, through: topology.linkageLinks)
                    for arm in tipEnds {
                        guard let armID = arm.entityId, armID != id, let b = topology.lineLengths[armID],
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
        values[offset] = point.x / scale; values[offset + 1] = point.y / scale
    }

    private func lineEndpointOffset(_ reference: SketchRef) -> Int? {
        guard reference.role == .start || reference.role == .end,
              let id = reference.entityId, let index = positions[id], draft.entities[index].curve.kind == .line
        else { return nil }
        return offsets[index] + (reference.role == .end ? 2 : 0)
    }

    mutating func seededAlignedDimensions(from values: [Double], includeDiagonals: Bool) throws -> [Double]? {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        let diagonals = includeDiagonals ? topology.distanceIndices : []
        guard !topology.minimumLengthIndices.isEmpty || !diagonals.isEmpty else { return nil }
        let coordinateLimit = draft.coordinateSpace.coordinateLimit
        var seeded = values
        func group(_ ref: SketchRef, on axis: Int) -> Set<SketchRef> {
            reachable(from: ref, through: topology.axisLinks[axis])
        }
        func axisGroups(_ ref: SketchRef) -> [Set<SketchRef>] { [group(ref, on: 0), group(ref, on: 1)] }
        func placeSide(_ group: Set<SketchRef>, at coordinate: Double, on axis: Int) {
            for endpoint in group { if let offset = lineEndpointOffset(endpoint) { seeded[offset + axis] = coordinate } }
        }
        func seedSide(from pinned: Set<SketchRef>, to moving: Set<SketchRef>, axis: Int, anchor: Double, displacement: Double) {
            let pinnedCoordinate = anchor / scale, storedAnchor = pinnedCoordinate * scale
            var coordinate = (storedAnchor + displacement) / scale
            if abs(coordinate * scale - storedAnchor) < minimum {
                coordinate = displacement > 0 ? coordinate.nextUp : coordinate.nextDown
            }
            guard abs(coordinate * scale) <= coordinateLimit else { return }
            // Move the whole joined side together. A Newton step from the old
            // width can otherwise leave one of the edges just below the limit.
            placeSide(pinned, at: pinnedCoordinate, on: axis); placeSide(moving, at: coordinate, on: axis)
        }
        for index in topology.minimumLengthIndices {
            let dimension = draft.constraints[index]
            guard let id = dimension.refs.first?.entityId, let entityIndex = positions[id], let axis = topology.lineAxes[id],
                  case .line(let a, let b) = draft.entities[entityIndex].curve else { continue }
            let delta = b[axis] - a[axis]
            guard abs(abs(delta) - minimum) > 2 * max(a[axis].ulp, b[axis].ulp) else { continue }
            let starts = group(SketchRef(id, .start), on: axis), ends = group(SketchRef(id, .end), on: axis)
            let fixedStart = starts.compactMap { topology.fixedPoints[$0]?[axis] }.min()
            let fixedEnd = ends.compactMap { topology.fixedPoints[$0]?[axis] }.min()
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
            Set(first.compactMap { ref in
                guard let id = ref.entityId, lineEndpointOffset(ref) != nil, topology.lineAxes[id] == axis,
                      second.contains(SketchRef(id, ref.role == .start ? .end : .start)) else { return nil }
                return id
            })
        }
        if includeDiagonals, !topology.minimumLengthIndices.isEmpty {
            // An anchored diagonal midpoint fixes both axes of a centered box.
            // Seed both projections together when either span is at the minimum
            // so numerical residuals cannot put its opposite sides below that limit.
            for constraint in draft.constraints {
                let diagonal: SketchRef, fixed: SketchRef
                switch (constraint.kind, constraint.refs.count) {
                case (.fixPoint, 1): diagonal = constraint.refs[0]; fixed = diagonal
                case (.midpoint, 2): diagonal = constraint.refs[1]; fixed = constraint.refs[0]
                default: continue
                }
                guard diagonal.role == .entity, let center = topology.fixedPoints[fixed], let id = diagonal.entityId,
                      let index = positions[id], case .line(let a, let b) = draft.entities[index].curve else { continue }
                let starts = axisGroups(SketchRef(id, .start)), ends = axisGroups(SketchRef(id, .end))
                let spans = (0..<2).compactMap { axis -> Double? in
                    guard starts[axis].isDisjoint(with: ends[axis]),
                          starts[axis].union(ends[axis]).allSatisfy({ topology.fixedPoints[$0] == nil }) else { return nil }
                    let magnitudes = Set(alignedSides(from: starts[axis], to: ends[axis], axis: axis).compactMap { topology.lineLengths[$0] })
                    guard magnitudes.count == 1, let magnitude = magnitudes.first else { return nil }
                    return b[axis] < a[axis] ? -magnitude : magnitude
                }
                guard spans.count == 2, spans.contains(where: { abs($0) == minimum }) else { continue }
                for axis in 0..<2 {
                    let halfSpan = spans[axis] / 2
                    let start = (center[axis] - halfSpan) / scale
                    var end = (center[axis] + halfSpan) / scale
                    if abs(end * scale - start * scale) < minimum { end = halfSpan > 0 ? end.nextUp : end.nextDown }
                    guard abs(start * scale) <= coordinateLimit, abs(end * scale) <= coordinateLimit else { continue }
                    placeSide(starts[axis], at: start, on: axis); placeSide(ends[axis], at: end, on: axis)
                }
            }
        }
        for index in diagonals {
            let diagonal = draft.constraints[index]
            guard case .scalar(let distance) = diagonal.value,
                  SketchConstraint.linearDimensionRange.contains(distance) else { continue }
            for (first, second) in [(diagonal.refs[0], diagonal.refs[1]), (diagonal.refs[1], diagonal.refs[0])] {
                let starts = axisGroups(first), ends = axisGroups(second)
                let anchors = (0..<2).compactMap { axis in starts[axis].compactMap { topology.fixedPoints[$0]?[axis] }.min() }
                guard anchors.count == 2, ends.allSatisfy({ $0.allSatisfy { topology.fixedPoints[$0] == nil } }),
                      let a = draft.point(first), let b = draft.point(second) else { continue }
                let sides = (0..<2).map { alignedSides(from: starts[$0], to: ends[$0], axis: $0) }
                guard sides.allSatisfy({ !$0.isEmpty }) else { continue }
                let driven = sides.enumerated().flatMap { axis, ids in ids.compactMap { topology.lineLengths[$0].map { (axis, $0) } } }
                guard driven.count == 1, let (knownAxis, known) = driven.first else { continue }
                guard distance >= hypot(known, minimum) else {
                    throw SketchError.invalid("This point distance would make an aligned side shorter than 0.001 mm.")
                }
                freeDiagonalAxes[index] = 1 - knownAxis
                let unknown = max(minimum, sqrt((distance - known) * (distance + known)))
                // Near the known side length a small diagonal residual can
                // hide a large width error. Seed both exact projections.
                for axis in 0..<2 {
                    let sign = b[axis] < a[axis] ? -1.0 : 1.0
                    seedSide(from: starts[axis], to: ends[axis], axis: axis, anchor: anchors[axis],
                             displacement: sign * (axis == knownAxis ? known : unknown))
                }
            }
        }
        return seeded == values ? nil : seeded
    }

    func rankRowOverrides(_ values: [Double], in residual: Residual) -> [Int: [Int: Double]] {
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
        for index in topology.axisDistanceIndices {
            guard let projection = fixedArcProjection(draft.constraints[index]), projection.isExtremum else { continue }
            // With the center, radius, and other point fixed, an exact extremum
            // fixes the endpoint angle even though its axial derivative vanishes.
            let start = offsets[projection.entity]
            var row = [start + 3: 1.0]
            if projection.role == .end { row[start + 4] = 1 }
            rows[residual.constraintRows[index].lowerBound] = row
        }
        return rows
    }

    private struct FixedArcProjection {
        let entity: Int, axis: Int, role: SketchRef.Role
        let displacement: Double, radius: Double
        let isExtremum: Bool
    }

    private func fixedArcProjection(_ constraint: SketchConstraint) -> FixedArcProjection? {
        guard let axis = constraint.kind.distanceAxis, case .scalar(let value) = constraint.value else { return nil }
        func fixedPoint(_ ref: SketchRef) -> Point2? {
            if let fixed = topology.fixedPoints[ref] { return fixed }
            let known = reachable(from: ref, through: topology.centerLinks).compactMap { topology.fixedPoints[$0] }
            guard let point = known.first, known.allSatisfy({ $0 == point }) else { return nil }
            return point
        }
        for moving in [1, 0] {
            let endpoint = constraint.refs[moving]
            guard endpoint.role.isEndpoint, let id = endpoint.entityId, !topology.lockedCurves.contains(id),
                  let entity = positions[id], draft.entities[entity].curve.kind == .arc,
                  let radius = topology.drivenRadii[id], let center = fixedPoint(SketchRef(id, .center)),
                  let other = fixedPoint(constraint.refs[1 - moving]) else { continue }
            let target = other[axis] + (moving == 1 ? value : -value), delta = target - center[axis]
            let roundoff = 8 * max(target.ulp, center[axis].ulp, radius.ulp)
            guard abs(delta) <= radius + roundoff else { continue }
            return FixedArcProjection(entity: entity, axis: axis, role: endpoint.role,
                                      displacement: min(radius, max(-radius, delta)), radius: radius,
                                      isExtremum: abs(abs(delta) - radius) <= roundoff)
        }
        return nil
    }

    func seededProjectedArcEnds(from values: [Double]) -> [Double]? {
        var seeded = values
        for index in topology.axisDistanceIndices {
            guard let arc = fixedArcProjection(draft.constraints[index]) else { continue }
            let start = offsets[arc.entity], absDelta = abs(arc.displacement)
            let prior = values[start + 3] + (arc.role == .end ? values[start + 4] : 0)
            let other = arc.axis == 0 ? sin(prior) : cos(prior)
            // Use the side of the old endpoint while seeding an angular move
            // away from a stalled cardinal direction.
            let height = sqrt((arc.radius - absDelta) * (arc.radius + absDelta))
            var radial = Point2.zero
            radial[arc.axis] = arc.displacement; radial[1 - arc.axis] = other < 0 ? -height : height
            if !seedArcEndpoint(arc.role, on: arc.entity, toward: atan2(radial.y, radial.x), into: &seeded) {
                radial[1 - arc.axis] = -radial[1 - arc.axis]
                _ = seedArcEndpoint(arc.role, on: arc.entity, toward: atan2(radial.y, radial.x), into: &seeded)
            }
        }
        return seeded == values ? nil : seeded
    }

    private func seedDrivenArcChords(into values: inout [Double]) {
        guard !topology.drivenRadii.isEmpty else { return }
        let joints = topology.coincidentLinks
        for constraint in draft.constraints {
            guard case .scalar(let length) = constraint.value else { continue }
            let first: SketchRef, second: SketchRef
            switch (constraint.kind, constraint.refs.count) {
            case (.length, 1):
                guard let line = constraint.refs[0].entityId, let index = positions[line],
                      draft.entities[index].curve.kind == .line else { continue }
                (first, second) = (SketchRef(line, .start), SketchRef(line, .end))
            case (.distance, 2): (first, second) = (constraint.refs[0], constraint.refs[1])
            default: continue
            }
            let otherEnds = [second] + (joints[second] ?? [])
            for candidate in [first] + (joints[first] ?? []) {
                guard let id = candidate.entityId, candidate.role == .start || candidate.role == .end,
                      otherEnds.contains(SketchRef(id, candidate.role == .start ? .end : .start)) else { continue }
                seedDrivenArcChord(id, length: length, joints: joints, into: &values)
            }
        }
    }

    private func seedDrivenArcChord(_ id: CADID, length: Double, joints: [SketchRef: [SketchRef]], into values: inout [Double]) {
        guard !topology.lockedCurves.contains(id), let index = positions[id],
              case .arc(let center, let priorRadius, let angle, let sweep) = draft.entities[index].curve,
              let radius = topology.drivenRadii[id], SketchConstraint.linearDimensionRange.contains(length),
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
        values[start + 3] = resizedAngle; values[start + 4] = resizedSweep
        let arc = Curve.arc(center: center, radius: radius, startAngle: resizedAngle, sweep: resizedSweep)
        for role in [SketchRef.Role.start, .end] {
            guard let point = arc.point(role) else { continue }
            for endpoint in joints[SketchRef(id, role)] ?? [] { seedLineEndpoint(endpoint, at: point, into: &values) }
        }
    }

    private func splineOffset(of role: SketchRef.Role) -> Int? {
        switch role { case .start: 0; case .control1: 2; case .control2: 4; case .end: 6; default: nil }
    }

    private func seedArcEndpoint(_ role: SketchRef.Role, on entity: Int, toward angle: Double, into values: inout [Double]) -> Bool {
        let start = offsets[entity], priorStart = values[start + 3], priorSweep = values[start + 4]
        let first = role == .start ? angle : priorStart, last = role == .end ? angle : priorStart + priorSweep
        let magnitude = Curve.positiveAngle(priorSweep > 0 ? last - first : first - last)
        guard magnitude > 0 else { return false }
        values[start + 3] = first; values[start + 4] = priorSweep > 0 ? magnitude : -magnitude
        return true
    }

    func seedDraggedPoint(_ drag: SketchSolver.Drag, into values: inout [Double]) -> Bool {
        let role = drag.reference.role
        guard draft.coordinateSpace.contains(drag.position),
              let id = drag.reference.entityId, !topology.lockedCurves.contains(id), let entity = positions[id] else { return false }
        let start = offsets[entity]
        switch draft.entities[entity].curve {
        case .point:
            guard role == .point else { return false }
            let destination = drag.position / scale
            values[start] = destination.x; values[start + 1] = destination.y
        case .line:
            guard role == .start || role == .end else { return false }
            let index = start + (role == .start ? 0 : 2), destination = drag.position / scale
            values[index] = destination.x; values[index + 1] = destination.y
        case .arc:
            guard role == .start || role == .end else { return false }
            let offset = drag.position - Point2(values[start], values[start + 1]) * scale
            guard offset != .zero else { return false }
            return seedArcEndpoint(role, on: entity, toward: atan2(offset.y, offset.x), into: &values)
        case .circle: return false
        case .spline:
            guard let offset = splineOffset(of: role) else { return false }
            let destination = drag.position / scale
            values[start + offset] = destination.x; values[start + offset + 1] = destination.y
        }
        return true
    }

    mutating func seededVariables() throws -> [Double] {
        var seeded = withDrivenRadii(variables)
        seedDrivenArcChords(into: &seeded)
        var seeds: [Int: Double] = [:]
        func offset(for ref: SketchRef) -> Int? {
            guard let id = ref.entityId, !topology.lockedCurves.contains(id), let index = positions[id] else { return nil }
            switch draft.entities[index].curve {
            case .point: return ref.role == .point ? offsets[index] : nil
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
                pair = constraint.refs; distance = length
            case .tangent, .tangentInside:
                pair = constraint.refs.compactMap(centerReference)
                guard pair.count == 2, let firstID = pair[0].entityId, let secondID = pair[1].entityId,
                      let first = positions[firstID], let second = positions[secondID],
                      let a = draft.entities[first].curve.radius, let b = draft.entities[second].curve.radius else { continue }
                if constraint.kind == .tangentInside {
                    guard !reachable(from: firstID, through: topology.equalRadiusNeighbors).contains(secondID) else {
                        throw SketchError.invalid("Internal tangency requires different radii.")
                    }
                    guard !reachable(from: pair[0], through: topology.centerLinks).contains(pair[1]) else {
                        throw SketchError.invalid("Internally tangent curves need distinct centers.")
                    }
                    if let (newA, newB) = knownTangentRadii(pair[0], pair[1]) {
                        guard newA != newB else { throw SketchError.invalid("Internal tangency requires different radii.") }
                        distance = abs(newA - newB)
                        if (a < b) != (newA < newB) || distance <= SketchSolver.linearTolerance,
                           let from = draft.point(pair[0]), let to = draft.point(pair[1]), from != to {
                            // Seed along the previous center direction when the
                            // enclosing curve changes or the gap is near zero.
                            let delta = distance * simd_normalize(to - from), middle = from + (to - from) * 0.5
                            let fixedFirst = topology.centerAnchors[pair[0]], fixedSecond = topology.centerAnchors[pair[1]]
                            let firstCenter = (fixedFirst ?? fixedSecond.map { $0 - delta } ?? middle - delta * 0.5) / scale
                            let secondCenter = (fixedSecond ?? fixedFirst.map { $0 + delta } ?? middle + delta * 0.5) / scale
                            for (index, center) in [(first, firstCenter), (second, secondCenter)] {
                                seeded[offsets[index]] = center.x; seeded[offsets[index] + 1] = center.y
                            }
                        }
                    } else {
                        let firstRadius = topology.tangentRadii[firstID]
                        if let fixedRadius = firstRadius ?? topology.tangentRadii[secondID],
                           let firstCenter = topology.centerAnchors[pair[0]],
                           let secondCenter = topology.centerAnchors[pair[1]] {
                            let gap = simd_distance(firstCenter, secondCenter), outerIsFirst = a >= b
                            let signedGap = (firstRadius != nil) == outerIsFirst ? gap : -gap
                            let previous = fixedRadius - signedGap, alternate = fixedRadius + signedGap
                            let range = Curve.supportedRadiusRange, roundoff = 8 * max(fixedRadius.ulp, gap.ulp)
                            if (previous < range.lowerBound - roundoff || previous > range.upperBound + roundoff)
                                && range.contains(alternate) {
                                // A driving center edit can require the previously inner
                                // curve to enclose its mate. The other branch has no valid radius.
                                alternateEnclosures[constraint.id] = !outerIsFirst
                                seeded[offsets[firstRadius == nil ? first : second] + 2] = alternate / scale
                                for (index, center) in [(first, firstCenter), (second, secondCenter)] {
                                    seeded[offsets[index]] = center.x / scale; seeded[offsets[index] + 1] = center.y / scale
                                }
                                continue
                            }
                        }
                        distance = abs(a - b)
                    }
                } else {
                    distance = a + b
                }
            default: continue
            }
            guard distance > 0, distance.isFinite, let a = draft.point(pair[0]), let b = draft.point(pair[1]),
                  simd_distance(a, b) <= 1e-10 else { continue }
            let first = offset(for: pair[0]), second = offset(for: pair[1])
            guard first != second else { continue }
            // A positive distance has no central-difference gradient at coincident points.
            let step = max(1e-7, min(0.01, distance / scale * 0.1))
            for endpoint in [first, second].compactMap({ $0 }) { seeds[endpoint] = max(step, seeds[endpoint] ?? 0) }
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
        let limit = draft.coordinateSpace.coordinateLimit, scaledLimit = limit / scale
        func coordinate(_ scaled: Double) -> Double {
            abs(scaled) == scaledLimit ? (scaled.sign == .minus ? -limit : limit) : scaled * scale
        }
        func point(at index: Int) -> Point2 { Point2(coordinate(values[index]), coordinate(values[index + 1])) }
        func radius(_ id: CADID, _ scaled: Double) -> Double {
            // Restore the driving value if normalization alone rounded it.
            if let driven = topology.drivenRadii[id], scaled == driven / scale { return driven }
            return scaled * scale
        }
        for position in result.entities.indices {
            let id = result.entities[position].id, index = offsets[position]
            if topology.lockedCurves.contains(id) && values[variableRange(for: position)].elementsEqual(variables[variableRange(for: position)]) {
                continue
            }
            let p = point(at: index)
            switch result.entities[position].curve {
            case .point: result.entities[position].curve = .point(p)
            case .line: result.entities[position].curve = .line(p, point(at: index + 2))
            case .circle: result.entities[position].curve = .circle(center: p, radius: radius(id, values[index + 2]))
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
        var result = Residual()
        try evaluate(values, drag: drag, into: &result)
        return result
    }

    func evaluate(_ values: [Double], drag: SketchSolver.Drag?, into result: inout Residual) throws {
        let entities = unpack(values).entities
        result.reset(constraintCount: draft.constraints.count)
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
        func vector(_ ref: SketchRef) throws -> Point2 { let (a, b) = try line(ref); return b - a }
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
                let gap = (outerOverride ?? (seedA >= seedB)) ? a - b : b - a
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
            let straight = try curve(first).kind == .line ? first : second, round = straight == first ? second : first
            let (a, b) = try line(straight)
            let distance = try signedDistance(center(round), from: a, to: b)
            if !preservesLineTangencySide { return try abs(distance) - radius(round) }
            guard case .line(let start, let end) = try initialCurve(straight),
                  let seed = try initialCurve(round).point(.center) else { throw invalid() }
            return try (signedDistance(seed, from: start, to: end) < 0 ? -1.0 : 1.0) * distance - radius(round)
        }
        func linear(_ value: Double) { result.add(value, scale: scale) }
        func difference(_ delta: Point2) { linear(delta.x); linear(delta.y) }
        func angle(_ value: Double, period: Double = 2 * .pi) {
            result.add(value.remainder(dividingBy: period), scale: 1, angle: .periodic(period))
        }
        func direction(_ ref: SketchRef) throws -> Double { let v = try vector(ref); return atan2(v.y, v.x) }
        func awayFromJoin(_ ref: SketchRef, on curve: Curve) throws -> Double {
            guard let tangent = curve.tangentAwayFromEndpoint(ref.role) else {
                throw SketchError.invalid("Tangent at Join needs a defined tangent at both endpoints.")
            }
            return atan2(tangent.y, tangent.x)
        }
        for constraint in draft.constraints {
            let start = result.values.count, kind = constraint.kind, refs = constraint.refs
            guard refs.count == kind.referenceCount else { throw invalid() }
            var dimension = 0.0
            if kind.hasScalar {
                guard case .scalar(let value) = constraint.value, value.isFinite else {
                    throw SketchError.invalid("Enter a finite driving dimension.")
                }
                switch kind {
                case .angle where !(value > 0 && value < 2 * .pi):
                    throw SketchError.invalid("Enter an angle greater than 0° and less than 360°.")
                case .radius where !Curve.supportedRadiusRange.contains(value):
                    throw SketchError.invalid("Enter a driving radius of at least 0.001 mm and at most 100,000 mm.")
                case .horizontalDistance, .verticalDistance:
                    guard SketchConstraint.axisDistanceRange.contains(value) else {
                        throw SketchError.invalid("Enter a driving offset between −200,000 mm and 200,000 mm.")
                    }
                case let k where k != .angle && k != .radius && !SketchConstraint.linearDimensionRange.contains(value):
                    throw SketchError.invalid("Enter a driving length of at least 0.001 mm and at most 200,000 mm.")
                default: break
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
                guard SketchConstraint.supportsTangentJoin(first.kind, second.kind) else { throw invalid() }
                // Outgoing tangents must oppose one another to keep the join smooth without a cusp.
                angle(try awayFromJoin(refs[1], on: second) - awayFromJoin(refs[0], on: first) - .pi)
            case .horizontal: angle(try direction(refs[0]), period: .pi)
            case .vertical: angle(try direction(refs[0]) - .pi / 2, period: .pi)
            case .horizontalAlignment, .verticalAlignment:
                guard refs[0] != refs[1] else { throw invalid() }
                let coordinate = kind == .horizontalAlignment ? 1 : 0
                linear(try point(refs[0])[coordinate] - point(refs[1])[coordinate])
            case .symmetricPoints:
                guard SketchConstraint.validSymmetricPointReferences(refs) else { throw invalid() }
                let first = try point(refs[0]), second = try point(refs[1])
                let (start, end) = try line(refs[2]), direction = end - start
                let tangent = direction / max(1e-12, simd_length(direction))
                let normal = Point2(-tangent.y, tangent.x)
                // The midpoint lies on the supporting line and the pair has no
                // separation along it. These are the two components of the
                // reflection error, including when both points lie on the axis.
                linear(simd_dot((first - start) + (second - start), normal))
                linear(simd_dot(second - first, tangent))
            case .parallel: angle(try direction(refs[1]) - direction(refs[0]), period: .pi)
            case .perpendicular: angle(try direction(refs[1]) - direction(refs[0]) - .pi / 2, period: .pi)
            case .equalLength: linear(try simd_length(vector(refs[0])) - simd_length(vector(refs[1])))
            case .equalRadius: linear(try radius(refs[0]) - radius(refs[1]))
            case .distance: linear(try simd_distance(point(refs[0]), point(refs[1])) - dimension)
            case .horizontalDistance, .verticalDistance:
                guard refs[0] != refs[1], let axis = kind.distanceAxis else { throw invalid() }
                linear(try point(refs[1])[axis] - point(refs[0])[axis] - dimension)
            case .length: linear(try simd_length(vector(refs[0])) - dimension)
            case .radius: linear(try radius(refs[0]) - dimension)
            case .angle: angle(try direction(refs[1]) - direction(refs[0]) - dimension)
            case .midpoint:
                let (a, b) = try line(refs[1])
                difference(try point(refs[0]) - (a + b) * 0.5)
            case .pointOnCurve:
                guard refs[0].entityId != refs[1].entityId, refs[1].role == .entity else { throw invalid() }
                let p = try point(refs[0])
                switch try curve(refs[1]) {
                case .line(let a, let b):
                    let direction = b - a, length = simd_length(direction)
                    let projection = simd_dot(p - a, direction) / max(1e-12, length)
                    let normal = signedDistance(p, from: a, to: b)
                    linear(normal)
                    result.addBound(projection - min(length, max(0, projection)), normal: normal, scale: scale)
                case .circle(let center, let radius):
                    linear(simd_distance(p, center) - radius)
                case .arc(let center, let radius, let start, let sweep):
                    let delta = p - center, distance = simd_length(delta)
                    let fromMiddle = (atan2(delta.y, delta.x) - (start + sweep / 2)).remainder(dividingBy: 2 * .pi)
                    let excess = max(0, abs(fromMiddle) - abs(sweep) / 2)
                    let normal = distance - radius
                    // With the radial error, this chord term gives the distance to the nearest allowed point.
                    let trim = 2 * sqrt(max(0, distance * radius)) * sin(excess / 2)
                    linear(normal)
                    result.addBound(trim, normal: normal, scale: scale)
                case .point, .spline: throw invalid()
                }
            case .fixPoint:
                guard case .point(let position) = constraint.value, draft.coordinateSpace.contains(position),
                      let actual = refs[0].role == .entity ? try curve(refs[0]).lineMidpoint : try point(refs[0]) else { throw invalid() }
                difference(actual - position)
            case .lockCurve:
                guard refs[0].role == .entity, let id = refs[0].entityId, let index = positions[id] else { throw invalid() }
                let first = offsets[index]
                switch draft.entities[index].curve.kind {
                case .point, .line: throw invalid()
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
                result.add(delta.x, scale: pointerScale); result.add(delta.y, scale: pointerScale)
            } else {
                difference(delta)
            }
        }
    }

    func jacobianPattern(for residual: Residual, drag: SketchSolver.Drag?, includingLockedCurves: Bool,
                         expired: () -> Bool) -> JacobianPattern? {
        let rows = residual.values.count, columns = variables.count
        var dependencies = Array(repeating: [Int](), count: columns)
        func include(_ entity: Int, rows: Range<Int>) {
            // Locked variables are constants during a solve. Their independent
            // rows only participate when classifying rank and redundancy.
            guard includingLockedCurves || !topology.lockedCurves.contains(draft.entities[entity].id) else { return }
            for variable in variableRange(for: entity) { dependencies[variable].append(contentsOf: rows) }
        }
        for (constraint, rowRange) in zip(draft.constraints, residual.constraintRows) {
            for entity in Set(constraint.refs.compactMap { $0.entityId.flatMap { positions[$0] } }) {
                include(entity, rows: rowRange)
            }
        }
        if let drag, let id = drag.reference.entityId, let entity = positions[id] {
            include(entity, rows: (rows - 2)..<rows)
        }
        var usedGroups = Array(repeating: Set<Int>(), count: rows)
        var groups: [[Int]] = []
        for (column, affected) in dependencies.enumerated() where !affected.isEmpty {
            if expired() { return nil }
            // Perturb columns together only when no constraint row depends on both.
            let used = affected.reduce(into: Set<Int>()) { $0.formUnion(usedGroups[$1]) }
            let group = groups.indices.first { !used.contains($0) } ?? groups.count
            if group == groups.count { groups.append([]) }
            groups[group].append(column)
            for row in affected { usedGroups[row].insert(group) }
        }
        return JacobianPattern(rows: rows, columns: columns, dependencies: dependencies, groups: groups)
    }
}

/// Thin SVD of the scaled Jacobian. Damping acts on its singular values.
@_spi(Spatial) public struct SketchFactorization {
    let rows: Int, columns: Int
    public private(set) var left: [Double] = [], right: [Double] = [], singular: [Double] = []
    public var rank: Int {
        let cutoff = max(1e-8, (singular.first ?? 0) * 1e-7)
        return singular.prefix { $0 > cutoff }.count
    }

    public init?(rows: Int, columns: Int, matrix: [Double], vectors: Bool = true, expired: () -> Bool = { false }) {
        self.rows = rows; self.columns = columns
        guard rows >= 0, columns >= 0, rows <= Int32.max, columns <= Int32.max, matrix.count == rows * columns else { return nil }
        guard rows > 0, columns > 0 else { return }
        guard matrix.allSatisfy(\.isFinite) else { return nil }
        let size = min(rows, columns)
        var m = Int32(rows), n = Int32(columns), lda = m, ldu = vectors ? m : 1, ldvt = vectors ? Int32(size) : 1
        var job = vectors ? Int8(83) : Int8(78), working = matrix // 'S' or 'N'
        singular = Array(repeating: 0, count: size)
        left = Array(repeating: 0, count: vectors ? rows * size : 1)
        right = Array(repeating: 0, count: vectors ? columns * size : 1)
        var integerWork = Array(repeating: Int32(0), count: 8 * size)
        func run(_ invoke: (inout [Double], inout Int32, inout Int32) -> Void) -> Int32? {
            var query = [0.0], workCount: Int32 = -1, info: Int32 = 0
            invoke(&query, &workCount, &info)
            guard info == 0, query[0] >= 1, query[0] <= Double(Int32.max), !expired() else { return nil }
            workCount = Int32(query[0].rounded(.up))
            var work = Array(repeating: 0.0, count: Int(workCount))
            invoke(&work, &workCount, &info)
            return info
        }
        guard var info = run({ work, count, status in
            dgesdd_(&job, &m, &n, &working, &lda, &singular, &left, &ldu, &right, &ldvt, &work, &count, &integerWork, &status)
        }) else { return nil }
        if info > 0, !expired() {
            // The faster driver can fail to diagonalize an ill-conditioned system.
            // Retry from the original Jacobian with the QR-based SVD driver.
            working = matrix; var secondJob = job
            guard let fallback = run({ work, count, status in
                dgesvd_(&job, &secondJob, &m, &n, &working, &lda, &singular, &left, &ldu, &right, &ldvt, &work, &count, &status)
            }) else { return nil }
            info = fallback
        }
        if info != 0 { return nil }
    }

    public func step(_ residual: [Double], damping: Double) -> [Double] {
        precondition(residual.count == rows && left.count == rows * singular.count && right.count == columns * singular.count)
        var result = Array(repeating: 0.0, count: columns)
        for (i, sigma) in singular.enumerated() {
            let projection = (0..<rows).reduce(0.0) { $0 + left[i * rows + $1] * residual[$1] }
            let weight = -projection * sigma / (sigma * sigma + damping)
            for column in 0..<columns { result[column] += right[column * singular.count + i] * weight }
        }
        return result
    }
}
