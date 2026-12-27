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
    public let status: Status, sketch: SketchDraft, linearResidual: Double, angularResidual: Double, degreesOfFreedom: Int?
}

public struct SketchSolver: Sendable {
    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    public static let linearTolerance = 0.00001
    public static let angularTolerance = 0.000001

    public struct Drag: Sendable {
        public let reference: SketchRef, position: Point2, cursorTolerance: Double?
        public init(_ reference: SketchRef, to position: Point2, cursorTolerance: Double? = nil) {
            self.reference = reference; self.position = position
            self.cursorTolerance = cursorTolerance.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
    }

    private let now: @Sendable () -> UInt64
    public init(now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) { self.now = now }

    public func solve(_ draft: SketchDraft, drag: Drag? = nil) throws -> SketchSolution {
        let span = Self.performance.beginInterval("Sketch solve", id: Self.performance.makeSignpostID())
        defer { Self.performance.endInterval("Sketch solve", span) }
        try Task.checkCancellation()
        let started = now(), expired = { Task.isCancelled || self.now() &- started >= 1_000_000_000 }
        let result: SketchSolution
        if draft.outlineOffsets.isEmpty && !draft.hasLinkedSketchCopies {
            result = try solveDraft(draft, drag: drag, expired: expired)
        } else {
            try draft.validateOutlineOffsets(); try draft.validateLinkedSketchCopies()
            if let entity = drag?.reference.entityId {
                if draft.linkedOutlineEntities.contains(entity) { throw SketchError.invalid("Make the linked offset independent before dragging its curves.") }
                if draft.linkedPatternEntities.contains(entity) { throw SketchError.invalid("Drag the pattern source curves or make the pattern independent.") }
                if draft.linkedMirrorEntities.contains(entity) { throw SketchError.invalid("Drag the mirror’s source or axis, or make the mirrored copy independent.") }
            }
            let outlineDraft = draft.linkedSketchCopySourceDraft
            let authored = try solveDraft(outlineDraft.outlineSourceDraft, drag: drag, expired: expired)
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
        var proposed = draft, degreesOfFreedom = 0, linear = 0.0, angular = 0.0, failure: SketchSolution.Status?
        for component in components {
            if expired() { failure = .nonconvergent; break }
            let input = SketchDraft(entities: component.indices.map { draft.entities[$0] },
                                    constraints: component.constraints, coordinateSpace: draft.coordinateSpace)
            let result = try solveComponent(input, drag: component.drag, expired: expired)
            linear = max(linear, result.linearResidual); angular = max(angular, result.angularResidual)
            guard let freedom = result.degreesOfFreedom else {
                failure = result.status; if result.status != .redundant { break }; continue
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
        let exact = try solveBranches(system, from: initial, drag: drag.map { Drag($0.reference, to: $0.position) }, expired: expired)
        guard canRetry(exact), let drag, drag.cursorTolerance != nil, !expired() else { return exact }
        return try solveBranches(system, from: initial, drag: drag, expired: expired)
    }

    private func solveBranches(_ equations: Equations, from initial: [Double], drag: Drag?, expired: () -> Bool) throws -> SketchSolution {
        var system = equations
        let alignedSeed = try system.seededAlignedDimensions(from: initial, includeDiagonals: drag == nil)
        let linkageSeed = drag == nil ? system.seededDistanceLinkages(from: alignedSeed ?? initial) : nil
        let preferred = linkageSeed ?? alignedSeed
        var result = try solve(system, from: preferred ?? initial, drag: drag, expired: expired)
        func retry(_ seed: [Double]?) throws {
            if canRetry(result), let seed, !expired() { result = try solve(system, from: seed, drag: drag, expired: expired) }
        }
        if preferred != nil { try retry(initial) }
        if linkageSeed != nil { try retry(system.seededDistanceLinkages(from: alignedSeed ?? initial, mirrored: true)) }
        var endpointSeed: [Double]?
        if canRetry(result), let drag, !expired() {
            var alt = initial
            if system.seedDraggedPoint(drag, into: &alt) { endpointSeed = alt; try retry(alt) }
        }
        let base = endpointSeed ?? initial
        if canRetry(result), !expired() { try retry(system.seededCurveIncidences(from: base)) }
        if canRetry(result), !expired() { try retry(system.seededProjectedArcEnds(from: base)) }
        if canRetry(result), !expired() { try retry(system.seededArcJoints(from: initial)) }
        guard canRetry(result), system.hasLineTangency, !expired() else { return result }
        system.preservesLineTangencySide = false
        try retry(initial)
        try retry(endpointSeed)
        return result
    }

    private func canRetry(_ result: SketchSolution) -> Bool { result.status == .inconsistent || result.status == .nonconvergent }

    private func solve(_ system: Equations, from initial: [Double], drag: Drag?, expired: () -> Bool) throws -> SketchSolution {
        let draft = system.draft
        var values = system.withLockedCurves(initial), residual = try system.residual(values, drag: drag)
        var damping = 1e-8, lastStep: (stepper: LMStepper, maximum: Double)?, currentStepper: LMStepper?
        var pattern: JacobianPattern?, workspace = JacobianWorkspace(), trial = Residual()
        var candidate = Array(repeating: 0.0, count: values.count)

        for _ in 0..<60 {
            if expired() { return solution(.nonconvergent, draft, residual) }
            if residual.accepted {
                var hard = try system.residual(values, drag: nil), sketch = system.unpack(values)
                if var stepInfo = lastStep {
                    let nearby = residual.nearbyDrag != nil, target = nearby ? hard.scaled + [0, 0] : residual.scaled
                    if let correction = stepInfo.stepper.step(target, damping: 1e-12, workspace: &workspace, expired: expired),
                       correction.allSatisfy({ abs($0) <= stepInfo.maximum }) {
                        for i in values.indices { candidate[i] = values[i] + correction[i] }
                        system.applyLockedCurves(to: &candidate)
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
                let bounded = system.withSolvedLimits(values)
                if bounded != values, (try? system.evaluate(bounded, drag: drag, into: &trial)) != nil, trial.accepted {
                    let refined = system.unpack(bounded)
                    if refined.entities.allSatisfy({ $0.curve.isValid(in: draft.coordinateSpace) }) {
                        values = bounded; hard = drag == nil ? trial : try system.residual(bounded, drag: nil); sketch = refined
                    }
                }
                guard let rankPattern = system.jacobianPattern(for: hard, drag: nil, includingLockedCurves: true, expired: expired),
                      let rank = try solvedRank(system, values, hard, pattern: rankPattern, workspace: &workspace, expired: expired),
                      !expired() else { return solution(.nonconvergent, draft, hard) }
                guard sketch.entities.allSatisfy({ $0.curve.isValid(in: sketch.coordinateSpace) }) else {
                    return solution(.inconsistent, draft, residual)
                }
                if rank < hard.values.count - hard.boundRows.count { return solution(.redundant, draft, hard) }
                let dof = values.count - rank
                return solution(dof == 0 ? .fullyConstrained : .underconstrained, sketch, hard, degreesOfFreedom: dof)
            }

            if currentStepper == nil {
                if pattern == nil { pattern = system.jacobianPattern(for: residual, drag: drag, includingLockedCurves: false, expired: expired) }
                guard let activePattern = pattern,
                      let computed = try buildStepper(system, values, residual, drag: drag, pattern: activePattern, workspace: &workspace, expired: expired) else {
                    return solution(.nonconvergent, draft, residual)
                }
                currentStepper = computed
            }

            guard var stepper = currentStepper else { return solution(.nonconvergent, draft, residual) }
            residual.fillScaled(into: &workspace.scaledResidual)
            guard let step = stepper.step(workspace.scaledResidual, damping: damping, workspace: &workspace, expired: expired) else {
                return solution(.nonconvergent, draft, residual)
            }
            currentStepper = stepper

            var finite = true
            for i in values.indices {
                let v = values[i] + step[i]
                if !v.isFinite { finite = false; break }
                candidate[i] = v
            }
            guard finite else { return solution(.nonconvergent, draft, residual) }
            system.applyLockedCurves(to: &candidate)

            if (try? system.evaluate(candidate, drag: drag, into: &trial)) != nil, trial.norm < residual.norm {
                swap(&values, &candidate); swap(&residual, &trial); currentStepper = nil
                damping = max(1e-12, damping * 0.3)
                if residual.accepted { lastStep = (stepper, step.reduce(0) { max($0, abs($1)) }) }
            } else {
                damping *= 10
                if damping > 1e8 { return solution(.inconsistent, draft, residual) }
            }
            if !residual.accepted && step.allSatisfy({ abs($0) < 1e-13 }) {
                if !stepper.usedSVD,
                   let svdStep = stepper.svdOnlyStep(workspace.scaledResidual, damping: damping, expired: expired),
                   !svdStep.allSatisfy({ abs($0) < 1e-13 }) { currentStepper = stepper; continue }
                return solution(.inconsistent, draft, residual)
            }
        }
        return solution(.nonconvergent, draft, residual)
    }

    private func solution(_ status: SketchSolution.Status, _ draft: SketchDraft, _ residual: Residual, degreesOfFreedom: Int? = nil) -> SketchSolution {
        SketchSolution(status: status, sketch: draft, linearResidual: residual.linear, angularResidual: residual.angular, degreesOfFreedom: degreesOfFreedom)
    }

    private func fillJacobian(_ system: Equations, _ values: [Double], _ residual: Residual, drag: Drag?,
                              pattern: JacobianPattern, forRank: Bool, workspace: inout JacobianWorkspace,
                              expired: () -> Bool) throws -> Bool {
        let rows = pattern.rows, columns = pattern.columns
        workspace.prepare(rows: rows, columns: columns, values: values, baseSteps: system.steps, forRank: forRank)
        let rankRows = forRank ? system.rankRowOverrides(values, in: residual) : [:]
        var allFinite = true

        for (groupIndex, group) in pattern.groups.enumerated() {
            if expired() { return false }
            let touched = pattern.groupConstraints[groupIndex], groupDrag = pattern.groupHasDrag[groupIndex] ? drag : nil
            for col in group { workspace.workValues[col] = values[col] + workspace.steps[col] }
            try system.evaluateSubset(workspace.workValues, constraints: touched, rowStarts: pattern.constraintRowStarts,
                                      drag: groupDrag, dragRow: rows - 2, valuesOut: &workspace.upperValues, scalesOut: &workspace.upperScales)
            for col in group { workspace.workValues[col] = values[col] - workspace.steps[col] }
            try system.evaluateSubset(workspace.workValues, constraints: touched, rowStarts: pattern.constraintRowStarts,
                                      drag: groupDrag, dragRow: rows - 2, valuesOut: &workspace.lowerValues, scalesOut: &workspace.lowerScales)
            for col in group { workspace.workValues[col] = values[col] }

            for col in group {
                let colStart = col * rows, denom = 2 * workspace.steps[col]
                for row in pattern.dependencies[col] {
                    if forRank && residual.boundRows.contains(row) { continue }
                    let value: Double
                    if let override = rankRows[row] { value = override[col, default: 0] }
                    else {
                        let raw = (workspace.upperValues[row] / workspace.upperScales[row]) - (workspace.lowerValues[row] / workspace.lowerScales[row])
                        value = (residual.angles[row]?.period.map { raw.remainder(dividingBy: $0) } ?? raw) / denom
                    }
                    if !value.isFinite { allFinite = false }
                    workspace.matrix[colStart + row] = value
                    if forRank { workspace.rowMaximum[row] = max(workspace.rowMaximum[row], abs(value)) }
                }
            }
        }
        guard allFinite else { return false }
        if forRank {
            for col in values.indices {
                let start = col * rows, affected = pattern.dependencies[col]
                for row in affected where workspace.rowMaximum[row] > 1e-12 { workspace.matrix[start + row] /= workspace.rowMaximum[row] }
                let maximum = affected.reduce(0.0) { max($0, abs(workspace.matrix[start + $1])) }
                if maximum > 1e-12 { for row in affected { workspace.matrix[start + row] /= maximum } }
            }
        }
        return !expired()
    }

    private func buildStepper(_ system: Equations, _ values: [Double], _ residual: Residual, drag: Drag?,
                              pattern: JacobianPattern, workspace: inout JacobianWorkspace, expired: () -> Bool) throws -> LMStepper? {
        guard pattern.rows > 0, pattern.columns > 0 else { return LMStepper(rows: pattern.rows, columns: pattern.columns, pattern: pattern, matrix: []) }
        guard try fillJacobian(system, values, residual, drag: drag, pattern: pattern, forRank: false, workspace: &workspace, expired: expired) else { return nil }
        return LMStepper(rows: pattern.rows, columns: pattern.columns, pattern: pattern, matrix: workspace.matrix)
    }

    private func solvedRank(_ system: Equations, _ values: [Double], _ residual: Residual, pattern: JacobianPattern,
                            workspace: inout JacobianWorkspace, expired: () -> Bool) throws -> Int? {
        guard pattern.rows > 0, pattern.columns > 0 else { return 0 }
        guard try fillJacobian(system, values, residual, drag: nil, pattern: pattern, forRank: true, workspace: &workspace, expired: expired) else { return nil }
        if let rank = certifiedFullRank(pattern, boundRows: residual.boundRows, workspace: &workspace) { return rank }
        return SketchFactorization(rows: pattern.rows, columns: pattern.columns, matrix: workspace.matrix, vectors: false, expired: expired)?.rank
    }

    /// Proves that every unbounded row is independent without an SVD. The Gram matrix stays positive definite after the shift
    /// only when each singular value clears SketchFactorization's rank threshold. Returns nil when that is not certain.
    private func certifiedFullRank(_ pattern: JacobianPattern, boundRows: Set<Int>, workspace: inout JacobianWorkspace) -> Int? {
        let rows = pattern.rows, rank = rows - boundRows.count
        guard rows > 24, rank <= pattern.columns else { return nil }
        JacobianWorkspace.resize(&workspace.choleskyBuffer, count: rows * rows)
        var rowSums = Array(repeating: 0.0, count: rows), largestColumn = 0.0
        for column in 0..<pattern.columns {
            let affected = pattern.dependencies[column], start = column * rows
            var columnSum = 0.0
            for i in affected.indices {
                let row = affected[i], value = workspace.matrix[start + row], base = row * rows
                if value == 0 { continue }
                rowSums[row] += abs(value); columnSum += abs(value)
                for j in i..<affected.count {
                    let product = value * workspace.matrix[start + affected[j]]
                    workspace.choleskyBuffer[base + affected[j]] += product
                }
            }
            largestColumn = max(largestColumn, columnSum)
        }
        // The largest singular value squared is at most the row-sum norm times the column-sum norm.
        let bound = largestColumn * (rowSums.max() ?? 0)
        let trace = (0..<rows).reduce(0.0) { $0 + workspace.choleskyBuffer[$1 * rows + $1] }
        let shift = 4e-14 * bound + 1e-15 + 2 * Double(rows + 1) * Double.ulpOfOne * trace
        for row in 0..<rows {
            if boundRows.contains(row) { workspace.choleskyBuffer[row * rows + row] = 1 }
            else { workspace.choleskyBuffer[row * rows + row] -= shift }
        }
        var uplo = Int8(76), n = Int32(rows), lda = n, info: Int32 = 0 // 'L'
        dpotrf_(&uplo, &n, &workspace.choleskyBuffer, &lda, &info)
        return info == 0 ? rank : nil
    }
}

// MARK: - Sparse Jacobian Pattern, Workspace, and Cholesky/SVD LM Stepper

private struct JacobianPattern {
    let rows: Int, columns: Int, dependencies: [[Int]], rowColumns: [[Int]]
    let groups: [[Int]], groupConstraints: [[Int]], groupHasDrag: [Bool], constraintRowStarts: [Int]
}

private struct JacobianWorkspace {
    var workValues: [Double] = [], steps: [Double] = [], matrix: [Double] = [], rowMaximum: [Double] = []
    var upperValues: [Double] = [], upperScales: [Double] = [], lowerValues: [Double] = [], lowerScales: [Double] = []
    var choleskyBuffer: [Double] = [], rhsBuffer: [Double] = [], stepBuffer: [Double] = [], scaledResidual: [Double] = []

    static func resize(_ buffer: inout [Double], count: Int, zeroing: Bool = true) {
        if buffer.count != count { buffer = Array(repeating: 0, count: count) }
        else if zeroing { buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
    }

    mutating func prepare(rows: Int, columns: Int, values: [Double], baseSteps: [Double], forRank: Bool) {
        workValues = values
        if steps.count != values.count { steps = Array(repeating: 0, count: values.count) }
        for i in values.indices { steps[i] = max(baseSteps[i], 32 * Double.ulpOfOne * max(1, abs(values[i]))) }
        Self.resize(&matrix, count: rows * columns)
        Self.resize(&upperValues, count: rows, zeroing: false); Self.resize(&upperScales, count: rows, zeroing: false)
        Self.resize(&lowerValues, count: rows, zeroing: false); Self.resize(&lowerScales, count: rows, zeroing: false)
        if forRank { Self.resize(&rowMaximum, count: rows) }
    }
}

private struct LMStepper {
    let rows: Int, columns: Int
    private let pattern: JacobianPattern, matrix: [Double], normalMatrix: [Double]
    private let normalSize: Int, dualForm: Bool, maxDiagonal: Double
    private var svd: SketchFactorization?
    var usedSVD: Bool { svd != nil }

    init(rows: Int, columns: Int, pattern: JacobianPattern, matrix: [Double]) {
        self.rows = rows; self.columns = columns; self.pattern = pattern; self.matrix = matrix
        guard rows > 0, columns > 0 else { normalMatrix = []; normalSize = 0; dualForm = false; maxDiagonal = 0; return }
        dualForm = rows < columns
        let k = dualForm ? rows : columns
        normalSize = k
        var normal = Array(repeating: 0.0, count: k * k)
        if !dualForm {
            for r in 0..<rows {
                let cols = pattern.rowColumns[r]
                for i in cols.indices {
                    let c1 = cols[i], v1 = matrix[c1 * rows + r], base = c1 * k
                    for j in i..<cols.count { normal[base + cols[j]] += v1 * matrix[cols[j] * rows + r] }
                }
            }
        } else {
            for c in 0..<columns {
                let dep = pattern.dependencies[c], colStart = c * rows
                for i in dep.indices {
                    let r1 = dep[i], v1 = matrix[colStart + r1], base = r1 * k
                    for j in i..<dep.count { normal[base + dep[j]] += v1 * matrix[colStart + dep[j]] }
                }
            }
        }
        var maxDiag = 0.0
        for i in 0..<k { maxDiag = max(maxDiag, normal[i * k + i]) }
        normalMatrix = normal; maxDiagonal = maxDiag
    }

    mutating func step(_ residual: [Double], damping: Double, workspace: inout JacobianWorkspace, expired: () -> Bool) -> [Double]? {
        guard rows > 0, columns > 0 else { return Array(repeating: 0, count: columns) }
        if svd == nil, normalSize > 24, damping >= maxDiagonal * 1e-11, let fast = choleskyStep(residual, damping: damping, workspace: &workspace) { return fast }
        return svdOnlyStep(residual, damping: damping, expired: expired)
    }

    mutating func svdOnlyStep(_ residual: [Double], damping: Double, expired: () -> Bool) -> [Double]? {
        if svd == nil {
            guard let computed = SketchFactorization(rows: rows, columns: columns, matrix: matrix, vectors: true, expired: expired) else { return nil }
            svd = computed
        }
        return svd?.step(residual, damping: damping)
    }

    private func choleskyStep(_ residual: [Double], damping: Double, workspace: inout JacobianWorkspace) -> [Double]? {
        let k = normalSize
        JacobianWorkspace.resize(&workspace.choleskyBuffer, count: k * k, zeroing: false)
        workspace.choleskyBuffer.withUnsafeMutableBufferPointer { dst in
            normalMatrix.withUnsafeBufferPointer { dst.baseAddress!.update(from: $0.baseAddress!, count: k * k) }
            for i in 0..<k { dst[i * k + i] += damping }
        }
        var uplo = Int8(76), n = Int32(k), lda = n, ldb = n, nrhs: Int32 = 1, info: Int32 = 0 // 'L'
        dpotrf_(&uplo, &n, &workspace.choleskyBuffer, &lda, &info)
        guard info == 0 else { return nil }

        JacobianWorkspace.resize(&workspace.rhsBuffer, count: k, zeroing: false)
        if !dualForm {
            for c in 0..<columns {
                var sum = 0.0; let colStart = c * rows
                for r in pattern.dependencies[c] { sum += matrix[colStart + r] * residual[r] }
                workspace.rhsBuffer[c] = -sum
            }
            dpotrs_(&uplo, &n, &nrhs, &workspace.choleskyBuffer, &lda, &workspace.rhsBuffer, &ldb, &info)
            return info == 0 && workspace.rhsBuffer.allSatisfy(\.isFinite) ? workspace.rhsBuffer : nil
        } else {
            for r in 0..<rows { workspace.rhsBuffer[r] = -residual[r] }
            dpotrs_(&uplo, &n, &nrhs, &workspace.choleskyBuffer, &lda, &workspace.rhsBuffer, &ldb, &info)
            guard info == 0, workspace.rhsBuffer.allSatisfy(\.isFinite) else { return nil }
            JacobianWorkspace.resize(&workspace.stepBuffer, count: columns, zeroing: false)
            for c in 0..<columns {
                var sum = 0.0; let colStart = c * rows
                for r in pattern.dependencies[c] { sum += matrix[colStart + r] * workspace.rhsBuffer[r] }
                guard sum.isFinite else { return nil }
                workspace.stepBuffer[c] = sum
            }
            return workspace.stepBuffer
        }
    }
}

// MARK: - Connected Component Partitioning, Residual, and Topology

private struct SketchComponent {
    var indices: [Int] = [], constraints: [SketchConstraint] = [], drag: SketchSolver.Drag?

    static func partition(_ draft: SketchDraft, drag: SketchSolver.Drag?) throws -> [Self] {
        let indices = Dictionary(uniqueKeysWithValues: draft.entities.enumerated().map { ($0.element.id, $0.offset) })
        var parent = Array(draft.entities.indices)
        func group(_ i: Int) -> Int { var r = i; while parent[r] != r { parent[r] = parent[parent[r]]; r = parent[r] }; return r }
        func entityIndex(_ ref: SketchRef) throws -> Int? {
            if ref == .origin { return nil }
            guard let id = ref.entityId, let idx = indices[id], (ref.role == .point) == (draft.entities[idx].curve.kind == .point) else {
                throw SketchError.invalid("Select geometry compatible with the constraint.")
            }
            return idx
        }
        let owners = try draft.constraints.map { constraint -> Int? in
            try Task.checkCancellation()
            let members = try constraint.refs.compactMap(entityIndex)
            guard let owner = members.first else { return nil }
            for member in members.dropFirst() { let a = group(owner), b = group(member); parent[max(a, b)] = min(a, b) }
            return owner
        }
        let constantGroup = draft.entities.count
        var components: [Int: Self] = [:]
        for i in draft.entities.indices { try Task.checkCancellation(); components[group(i), default: Self()].indices.append(i) }
        for (owner, constraint) in zip(owners, draft.constraints) { components[owner.map(group) ?? constantGroup, default: Self()].constraints.append(constraint) }
        if let drag { components[try entityIndex(drag.reference).map(group) ?? constantGroup, default: Self()].drag = drag }
        return components.sorted { $0.key < $1.key }.map(\.value)
    }
}

private struct Residual {
    enum Angle { case periodic(Double), signed; var period: Double? { if case .periodic(let v) = self { return v }; return nil } }
    var values: [Double] = [], scales: [Double] = [], angles: [Angle?] = [], constraintRows: [Range<Int>] = []
    var boundRows: Set<Int> = [], internalTangencySatisfied = true, nearbyDrag: (delta: Point2, tolerance: Double)?
    private var boundedDistance = 0.0

    var scaled: [Double] { values.indices.map { values[$0] / scales[$0] } }
    func fillScaled(into buffer: inout [Double]) {
        if buffer.count != values.count { buffer = Array(repeating: 0, count: values.count) }
        for i in values.indices { buffer[i] = values[i] / scales[i] }
    }
    var norm: Double { var s = 0.0; for i in values.indices { let v = values[i] / scales[i]; s += v * v }; return s }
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
    mutating func add(_ value: Double, scale: Double, angle: Angle? = nil) { values.append(value); scales.append(scale); angles.append(angle) }
    mutating func addBound(_ value: Double, normal: Double, scale: Double) {
        boundRows.insert(values.count); boundedDistance = max(boundedDistance, hypot(normal, value)); add(value, scale: scale)
    }
    private func maximum(angle: Bool) -> Double {
        var best = 0.0
        for i in 0..<(nearbyDrag == nil ? values.count : values.count - 2) where (angles[i] != nil) == angle { best = max(best, abs(values[i])) }
        return best
    }
}

private struct ConstraintTopology {
    var lockedCurves: Set<CADID> = [], drivenRadii: [CADID: Double] = [:], tangentRadii: [CADID: Double] = [:]
    var equalRadiusNeighbors: [CADID: [CADID]] = [:], coincidentLinks: [SketchRef: [SketchRef]] = [:], linkageLinks: [SketchRef: [SketchRef]] = [:]
    var axisLinks: [[SketchRef: [SketchRef]]] = [[:], [:]], lineAxes: [CADID: Int] = [:], lineLengths: [CADID: Double] = [:]
    var fixedPoints: [SketchRef: Point2] = [.origin: .zero], centerAnchors: [SketchRef: Point2] = [:], centerLinks: [SketchRef: [SketchRef]] = [:]
    var distanceIndices: [Int] = [], minimumLengthIndices: [Int] = [], pointOnCurveIndices: [Int] = [], axisDistanceIndices: [Int] = []
    var hasLineTangency = false

    init(_ draft: SketchDraft, positions: [CADID: Int]) {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        var explicitFixed: [SketchRef: Point2] = [:], tangencyAnchors: [SketchRef: Point2] = [:]
        var fixedByPos: [Point2: SketchRef] = [.zero: .origin], hasTangentInside = false
        func linkFixedCenter(_ ref: SketchRef, at pt: Point2) {
            if let existing = fixedByPos[pt] { addUndirectedEdge(existing, ref, to: &centerLinks) } else { fixedByPos[pt] = ref }
        }
        func linkPoint(_ a: SketchRef, _ b: SketchRef) {
            addUndirectedEdge(a, b, to: &linkageLinks); addUndirectedEdge(a, b, to: &axisLinks[0]); addUndirectedEdge(a, b, to: &axisLinks[1])
        }
        for (index, constraint) in draft.constraints.enumerated() {
            let refs = constraint.refs
            switch (constraint.kind, refs.count) {
            case (.lockCurve, _): if refs.first?.role == .entity, let id = refs.first?.entityId { lockedCurves.insert(id) }
            case (.radius, _):
                if let first = refs.first?.entityId, case .scalar(let v) = constraint.value, Curve.supportedRadiusRange.contains(v) { drivenRadii[first] = v }
            case (.equalRadius, 2): if let a = refs[0].entityId, let b = refs[1].entityId { addUndirectedEdge(a, b, to: &equalRadiusNeighbors) }
            case (.coincident, 2):
                addUndirectedEdge(refs[0], refs[1], to: &coincidentLinks); linkPoint(refs[0], refs[1]); addUndirectedEdge(refs[0], refs[1], to: &centerLinks)
                if refs.contains(.origin), let other = refs.first(where: { $0 != .origin }) {
                    if other.entityId != nil { tangencyAnchors[other] = .zero }
                    if other.role == .center { centerAnchors[other] = .zero }
                }
            case (.concentric, 2):
                let centers = refs.map { $0.entityId?.ref(.center) ?? $0 }
                addUndirectedEdge(centers[0], centers[1], to: &centerLinks)
                if centers.contains(.origin), let c = centers.first(where: { $0 != .origin }) {
                    centerAnchors[c] = .zero; if c.entityId != nil { tangencyAnchors[c] = .zero }
                }
            case (.horizontalAlignment, 2), (.verticalAlignment, 2):
                addUndirectedEdge(refs[0], refs[1], to: &axisLinks[constraint.kind == .horizontalAlignment ? 1 : 0])
            case (.horizontal, 1), (.vertical, 1):
                if let id = refs[0].entityId {
                    let axis = constraint.kind == .horizontal ? 0 : 1
                    lineAxes[id] = axis; addUndirectedEdge(id.ref(.start), id.ref(.end), to: &axisLinks[1 - axis])
                }
            case (.length, _):
                if constraint.value == .scalar(minimum) { minimumLengthIndices.append(index) }
                if refs.count == 1, let id = refs[0].entityId, case .scalar(let len) = constraint.value,
                   SketchConstraint.linearDimensionRange.contains(len) { lineLengths[id] = len }
            case (.distance, 2): distanceIndices.append(index)
            case (.horizontalDistance, 2), (.verticalDistance, 2): axisDistanceIndices.append(index)
            case (.pointOnCurve, 2): pointOnCurveIndices.append(index)
            case (.fixPoint, 1):
                if case .point(let pos) = constraint.value {
                    let ref = refs[0]
                    explicitFixed[ref] = pos; tangencyAnchors[ref] = pos
                    if ref.role == .center { centerAnchors[ref] = pos }
                    if pos == .zero { linkPoint(ref, .origin) }
                    linkFixedCenter(ref, at: pos)
                }
            case (.tangentInside, _): hasTangentInside = true
            case (.tangent, _):
                if !hasLineTangency, refs.contains(where: { $0.entityId.flatMap { positions[$0] }.map { draft.entities[$0].curve.kind == .line } == true }) {
                    hasLineTangency = true
                }
            default: break
            }
        }
        for id in lockedCurves {
            guard let index = positions[id] else { continue }
            let curve = draft.entities[index].curve
            if let radius = curve.radius { drivenRadii[id] = radius }
            for role in [SketchRef.Role.center, .start, .end, .control1, .control2] {
                guard let pt = curve.point(role) else { continue }
                let ref = id.ref(role); fixedPoints[ref] = pt
                if role == .center { if centerAnchors[ref] == nil { centerAnchors[ref] = pt }; linkFixedCenter(ref, at: pt) }
            }
        }
        for (ref, pos) in explicitFixed { fixedPoints[ref] = pos }
        var queue = draft.entities.map(\.id).filter { drivenRadii[$0] != nil }, head = 0
        while head < queue.count {
            let id = queue[head]; head += 1
            for neighbor in equalRadiusNeighbors[id] ?? [] where drivenRadii[neighbor] == nil { drivenRadii[neighbor] = drivenRadii[id]; queue.append(neighbor) }
        }
        tangentRadii = drivenRadii
        if hasTangentInside {
            for entity in draft.entities where entity.curve.kind == .arc && tangentRadii[entity.id] == nil {
                guard let center = tangencyAnchors[entity.ref(.center)],
                      let end = tangencyAnchors[entity.ref(.start)] ?? tangencyAnchors[entity.ref(.end)] else { continue }
                let r = simd_distance(center, end)
                if Curve.supportedRadiusRange.contains(r) { tangentRadii[entity.id] = r }
            }
        }
    }
}

// MARK: - Analytic Profile Recognition & Seeding

extension SketchDraft {
    private func recognizedProfiles<T>(minEntities: Int, requiring predicate: (SketchConstraint) -> Bool = { _ in true },
                                       _ extract: (AnalyticProfileRelations) -> [T]) -> [T] {
        guard entities.count >= minEntities, constraints.contains(where: predicate),
              Set(entities.map(\.id)).count == entities.count else { return [] }
        return extract(AnalyticProfileRelations(self))
    }

    public func dimensionedArcs() -> [ArcDimensions] { recognizedProfiles(minEntities: 4, requiring: { $0.kind == .angle }) { $0.guidedArcs(in: self).map(\.dimensions) } }
    public func dimensionedKeyways() -> [KeywayDimensions] { recognizedProfiles(minEntities: 5, requiring: { $0.kind == .midpoint }) { $0.keyways(in: self).map(\.dimensions) } }
    public func dimensionedKeyholes() -> [KeyholeDimensions] { recognizedProfiles(minEntities: 6, requiring: { $0.kind == .radius }) { $0.keyholes(in: self).map(\.dimensions) } }
    public func dimensionedBelts() -> [BeltDimensions] { recognizedProfiles(minEntities: 5, requiring: { $0.kind == .tangentAtJoin }) { $0.belts(in: self).map(\.dimensions) } }
    public func dimensionedSplinedShafts() -> [SplinedShaftDimensions] { recognizedProfiles(minEntities: 6 * Self.splinedShaftTeethRange.lowerBound) { $0.splinedShafts(in: self).map(\.dimensions) } }
    public func dimensionedDogboneRectangles() -> [RoundedRectangleDimensions] { recognizedProfiles(minEntities: 16, requiring: { $0.kind == .pointOnCurve }) { $0.relievedRectangles(in: self).filter { $0.tBoneAxis == nil }.map(\.dimensions) } }
    public func dimensionedTBoneRectangles() -> [RoundedRectangleDimensions] { recognizedProfiles(minEntities: 8, requiring: { $0.kind == .horizontalAlignment || $0.kind == .verticalAlignment }) { $0.relievedRectangles(in: self).filter { $0.tBoneAxis != nil }.map(\.dimensions) } }
    public func angledRectangles() -> [RectangleDimensions] { recognizedProfiles(minEntities: 7, requiring: { $0.kind == .angle }) { $0.angledRectangles(in: self).map(\.dimensions) } }
    public func angledRegularPolygons() -> [PolygonDimensions] { recognizedProfiles(minEntities: 7, requiring: { $0.kind == .midpoint }) { $0.angledRegularPolygons(in: self).map(\.dimensions) } }
    public func angledRoundedRectangles() -> [RoundedRectangleDimensions] { recognizedProfiles(minEntities: 15, requiring: { $0.kind == .angle }) { $0.angledRoundedRectangles(in: self).map(\.dimensions) } }
}

private extension SketchDraft {
    mutating func assignCurves(_ curves: [Curve], at indices: [Int]) { for (i, c) in zip(indices, curves) { entities[i].curve = c } }

    func seedingAnalyticProfiles() throws -> Self {
        guard entities.count >= 3 else { return self }
        let kinds = Set(constraints.map(\.kind))
        let hasRadius = kinds.contains(.radius) && entities.contains(where: { $0.curve.kind == .arc })
        let hasAngle = kinds.contains(.angle), hasMidpoint = kinds.contains(.midpoint), hasLength = kinds.contains(.length)
        let hasRectangles = hasAngle && entities.count >= 7 && entities.contains(where: { $0.construction && $0.curve.kind == .point })
        guard hasRadius || (hasAngle && entities.count >= 7) else { return self }
        let hasGuides = entities.count >= 4 && hasMidpoint && hasAngle
        let hasAlignment = kinds.contains(.horizontalAlignment) || kinds.contains(.verticalAlignment)
        let hasAxisGuides = hasLength && hasAlignment, hasBelts = hasLength && entities.count >= 5 && kinds.contains(.tangentAtJoin)
        let hasKeyways = entities.count >= 5 && hasMidpoint && hasLength
        let hasSplines = hasLength && entities.count >= 6 * Self.splinedShaftTeethRange.lowerBound && kinds.contains(.perpendicular)
        let hasReliefs = (entities.count >= 16 && hasRadius && kinds.contains(.pointOnCurve))
            || (entities.count >= 8 && hasRadius && hasAlignment && kinds.contains(.distance))
        guard hasGuides || hasAxisGuides || hasKeyways || hasSplines || hasBelts || hasReliefs else { return self }
        let index = AnalyticProfileRelations(self)
        var result = self
        if hasGuides && hasLength && entities.count >= 7 {
            for p in index.angledRegularPolygons(in: self) {
                result.assignCurves(try regularPolygonCurves(center: p.center, radius: p.radius, sides: p.dimensions.edgeIDs.count,
                                                             angle: p.angle, baseline: p.baseline, clockwise: p.clockwise), at: p.indices)
            }
        }
        if hasRectangles {
            for box in index.angledRectangles(in: self) { result.assignCurves(try box.curves(in: self), at: box.indices) }
            if hasRadius {
                for r in index.angledRoundedRectangles(in: self) {
                    let b = r.frame, frame = try b.curves(in: self)
                    result.assignCurves(frame, at: b.indices)
                    result.assignCurves(try roundedRectangleProfile(frame: frame, width: b.width, height: b.height, radius: r.radius,
                                                                    bearing: b.baseline + b.angle, clockwise: b.clockwise), at: r.indices)
                }
            }
        }
        guard hasRadius else { return result }
        if hasReliefs {
            for b in index.relievedRectangles(in: self) {
                result.assignCurves(try relievedRectangleCurves(anchor: b.anchor, placement: b.placement, width: b.width, height: b.height,
                                                                radius: b.radius, bearing: b.bearing, clockwise: b.clockwise, tBoneAxis: b.tBoneAxis), at: b.indices)
            }
        }
        if hasGuides {
            for a in index.guidedArcs(in: self) {
                result.assignCurves(try guidedArcCurves(center: a.center, pathRadius: a.radius, startAngle: a.bearing,
                                                        sweep: a.sweep, baseline: a.baseline, clockwise: a.clockwise), at: a.indices)
            }
            if entities.count >= 7 && kinds.contains(.concentric) { try index.seedArcSlots(in: &result) }
        }
        if hasAxisGuides {
            try index.seedShaftFlats(in: &result)
            for k in index.keyholes(in: self) {
                let c = try keyholeCurves(center: k.center, radius: k.radius, width: k.width, centerDistance: k.centerDistance, normal: k.normal, clockwise: k.clockwise)
                result.assignCurves(c.profile + c.guides, at: k.indices)
            }
        }
        if hasBelts {
            for b in index.belts(in: self) {
                let c = try beltCurves(center: b.center, firstRadius: b.firstRadius, secondRadius: b.secondRadius, centerDistance: b.distance, normal: b.normal, clockwise: b.clockwise)
                result.assignCurves(c.profile + [c.guide], at: b.indices)
            }
        }
        if hasSplines {
            for s in index.splinedShafts(in: self) {
                let c = try splinedShaftCurves(center: s.center, rootRadius: s.rootRadius, tipRadius: s.tipRadius, width: s.width,
                                               teeth: s.dimensions.teeth, angle: s.angle, baseline: s.baseline, clockwise: s.clockwise)
                result.assignCurves(c.profile + c.guides, at: s.indices)
            }
        }
        if hasKeyways {
            for k in index.keyways(in: self) {
                let c = try keywayCurves(center: k.center, radius: k.radius, width: k.width, offset: k.offset, direction: k.direction, clockwise: k.clockwise)
                result.assignCurves(c.profile + c.guides, at: k.indices)
            }
        }
        return result
    }
}

private struct AnalyticProfileRelations {
    let positions: [CADID: Int], byFirst: [SketchRef?: [SketchConstraint]]

    init(_ draft: SketchDraft) {
        positions = Dictionary(uniqueKeysWithValues: draft.entities.indices.map { (draft.entities[$0].id, $0) })
        byFirst = Dictionary(grouping: draft.constraints, by: { $0.refs.first })
    }

    func relation(_ kind: SketchConstraint.Kind, _ refs: [SketchRef]) -> SketchConstraint? { byFirst[refs.first]?.first { $0.kind == kind && $0.refs == refs } }
    func has(_ kind: SketchConstraint.Kind, _ refs: SketchRef...) -> Bool { relation(kind, refs) != nil }
    func scalar(_ kind: SketchConstraint.Kind, _ refs: SketchRef...) -> (id: CADID, value: Double)? {
        guard let c = relation(kind, refs), case .scalar(let v) = c.value else { return nil }; return (c.id, v)
    }
    func point(_ kind: SketchConstraint.Kind, _ refs: SketchRef...) -> (id: CADID, value: Point2)? {
        guard let c = relation(kind, refs), case .point(let p) = c.value else { return nil }; return (c.id, p)
    }
    func mate(_ kind: SketchConstraint.Kind, _ ref: SketchRef, _ role: SketchRef.Role) -> CADID? {
        byFirst[ref]?.first { $0.kind == kind && $0.refs.count == 2 && $0.refs[1].role == role }?.refs[1].entityId
    }
    func nextJoined(_ id: CADID, tangent: Bool = false) -> CADID? {
        let end = id.ref(.end)
        guard let next = mate(.coincident, end, .start) else { return nil }
        return !tangent || has(.tangentAtJoin, end, next.ref(.start)) ? next : nil
    }
    func closedLoop(from start: CADID, count: Int, tangent: Bool = false) -> [CADID]? {
        var ids = [start], current = start
        for _ in 1..<count { guard let next = nextJoined(current, tangent: tangent) else { return nil }; ids.append(next); current = next }
        return nextJoined(current, tangent: tangent) == start ? ids : nil
    }
    func unlockedIndices(_ ids: [CADID], in draft: SketchDraft) -> [Int]? {
        let indices = ids.compactMap { positions[$0] }
        guard indices.count == ids.count, Set(indices).count == ids.count,
              indices.allSatisfy({ !has(.lockCurve, draft.entities[$0].wholeReference) }) else { return nil }
        return indices
    }
    func baseline(_ base: SketchRef, in entities: [SketchEntity]) -> Double? {
        guard let id = base.entityId, let idx = positions[id], case .line(let p, let q) = entities[idx].curve else { return nil }
        if has(.horizontal, base) { return q.x > p.x ? 0 : .pi }
        if has(.vertical, base) { return q.y > p.y ? .pi / 2 : -.pi / 2 }
        return nil
    }
    func indexedAngle(in draft: SketchDraft, origin: SketchRef, width: SketchRef, driven: SketchRef,
                      excluding indices: [Int]) -> (index: Int, baseline: Double, angle: Double, id: CADID)? {
        guard let axisID = mate(.midpoint, origin, .entity), let i = positions[axisID], !indices.contains(i), draft.entities[i].construction else { return nil }
        let axis = axisID.ref(.entity)
        guard let direction = baseline(axis, in: draft.entities), !has(.lockCurve, axis),
              has(.equalLength, axis, width), let bearing = scalar(.angle, axis, driven) else { return nil }
        return (i, direction, bearing.value, bearing.id)
    }

    struct AngledPolygon { let dimensions: SketchDraft.PolygonDimensions; let indices: [Int]; let center: Point2; let radius, angle, baseline: Double; let clockwise: Bool }
    struct AngledRectangle {
        let dimensions: SketchDraft.RectangleDimensions; let indices: [Int]; let anchor: Point2; let placement: SketchDraft.RectanglePlacement
        let width, height, angle, baseline: Double; let guideAlongWidth, clockwise: Bool
        func curves(in draft: SketchDraft) throws -> [Curve] {
            try draft.angledRectangleCurves(anchor: anchor, placement: placement, width: width, height: height,
                                            angle: angle, baseline: baseline, guideAlongWidth: guideAlongWidth, clockwise: clockwise)
        }
    }
    struct RelievedRectangle {
        let dimensions: SketchDraft.RoundedRectangleDimensions; let indices: [Int]; let placement: SketchDraft.RectanglePlacement
        let anchor: Point2; let width, height, radius, bearing: Double; let clockwise: Bool; let tBoneAxis: SketchDraft.SlotAxis?
    }
    struct AngledRoundedRectangle { let dimensions: SketchDraft.RoundedRectangleDimensions; let frame: AngledRectangle; let indices: [Int]; let radius: Double }
    struct GuidedArc { let dimensions: SketchDraft.ArcDimensions; let indices: [Int]; let center: Point2; let radius, bearing, sweep, baseline: Double; let clockwise: Bool }
    struct SplinedShaft { let dimensions: SketchDraft.SplinedShaftDimensions; let indices: [Int]; let center: Point2; let rootRadius, tipRadius, width, baseline: Double; let angle: Double?; let clockwise: Bool }
    struct Keyway { let dimensions: SketchDraft.KeywayDimensions; let indices: [Int]; let center: Point2; let direction: SketchDraft.KeywayDirection; let radius, width, offset: Double; let clockwise: Bool }
    struct Belt { let dimensions: SketchDraft.BeltDimensions; let indices: [Int]; let center, normal: Point2; let firstRadius, secondRadius, distance: Double; let clockwise: Bool }
    struct Keyhole { let dimensions: SketchDraft.KeyholeDimensions; let indices: [Int]; let center, normal: Point2; let radius, width, centerDistance: Double; let clockwise: Bool }

    func angledRegularPolygons(in draft: SketchDraft) -> [AngledPolygon] {
        var polygons: [AngledPolygon] = []
        for anchor in draft.constraints where anchor.kind == .fixPoint && anchor.refs.count == 1 {
            let origin = anchor.refs[0]
            guard origin.role == .start, let firstID = origin.entityId, case .point(let center) = anchor.value,
                  let guideID = mate(.midpoint, origin, .entity), let firstEdge = mate(.coincident, firstID.ref(.end), .start) else { continue }
            let first = firstID.ref(.entity), guide = guideID.ref(.entity)
            guard let base = baseline(guide, in: draft.entities), has(.equalLength, guide, first),
                  let span = scalar(.length, first), let bearing = scalar(.angle, guide, first) else { continue }
            var spokeAt = [firstEdge: firstID]
            for link in byFirst[first] ?? [] where link.kind == .equalLength && link.refs.count == 2 {
                guard let spoke = link.refs[1].entityId, link.refs[1].role == .entity, has(.coincident, origin, spoke.ref(.start)),
                      let edge = mate(.coincident, spoke.ref(.end), .start) else { continue }
                spokeAt[edge] = spoke
            }
            let sides = spokeAt.count
            guard SketchDraft.polygonSideRange.contains(sides) else { continue }
            var edges: [CADID] = [], spokes: [CADID] = [], current = firstEdge, clockwise = false
            let step = 2 * Double.pi / Double(sides)
            for i in 0..<sides {
                guard let spoke = spokeAt.removeValue(forKey: current), let next = nextJoined(current) else { break }
                if i > 0 {
                    guard let turn = scalar(.angle, first, spoke.ref(.entity))?.value else { break }
                    if i == 1 { clockwise = turn > .pi }
                    guard abs(turn - (clockwise ? 2 * .pi - Double(i) * step : Double(i) * step)) <= SketchSolver.angularTolerance else { break }
                }
                edges.append(current); spokes.append(spoke); current = next
            }
            guard edges.count == sides, current == firstEdge, spokes.first == firstID,
                  let indices = unlockedIndices(edges + spokes + [guideID], in: draft),
                  indices.prefix(sides).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.dropFirst(sides).allSatisfy({ draft.entities[$0].construction }),
                  indices.allSatisfy({ draft.entities[$0].curve.kind == .line }) else { continue }
            polygons.append(.init(dimensions: .init(anchor: anchor.id, radius: span.id, edgeIDs: edges, angle: bearing.id),
                                  indices: indices, center: center, radius: span.value, angle: bearing.value, baseline: base, clockwise: clockwise))
        }
        return polygons
    }

    func angledRectangles(in draft: SketchDraft, construction: Bool = false) -> [AngledRectangle] {
        var boxes: [AngledRectangle] = []
        for bearing in draft.constraints where bearing.kind == .angle && bearing.refs.count == 2 {
            let guide = bearing.refs[0], first = bearing.refs[1]
            guard let base = guide.entityId, let a = first.entityId, let ids = closedLoop(from: a, count: 4),
                  let baseline = baseline(guide, in: draft.entities), case .scalar(let angle) = bearing.value else { continue }
            let b = ids[1], c = ids[2], d = ids[3], corner = a.ref(.start), second = b.ref(.entity)
            guard let diagonal = mate(.coincident, corner, .start), has(.coincident, c.ref(.start), diagonal.ref(.end)),
                  let ptRef = draft.constraints.first(where: { $0.kind == .midpoint && $0.refs.count == 2 && $0.refs[1] == guide })?.refs.first,
                  let center = ptRef.entityId, ptRef.role == .point, has(.midpoint, ptRef, diagonal.ref(.entity)),
                  has(.parallel, first, c.ref(.entity)), has(.parallel, second, d.ref(.entity)), has(.perpendicular, first, second),
                  let span = scalar(.length, first), let rise = scalar(.length, second),
                  let fixed = relation(.fixPoint, [corner]) ?? relation(.fixPoint, [ptRef]), case .point(let anchor) = fixed.value else { continue }
            let alongWidth = has(.equalLength, guide, first)
            guard alongWidth || has(.equalLength, guide, second), let indices = unlockedIndices(ids + [base, diagonal, center], in: draft),
                  indices.prefix(4).allSatisfy({ draft.entities[$0].construction == construction }),
                  indices.suffix(3).allSatisfy({ draft.entities[$0].construction }),
                  indices.prefix(6).allSatisfy({ draft.entities[$0].curve.kind == .line }),
                  draft.entities[indices[6]].curve.kind == .point,
                  case .line(let p, let q) = draft.entities[indices[0]].curve,
                  case .line(let r, let s) = draft.entities[indices[1]].curve else { continue }
            let cross = SketchGeometry2D.cross(q - p, s - r)
            guard cross != 0 else { continue }
            boxes.append(.init(dimensions: .init(anchor: fixed.id, width: span.id, height: rise.id, edgeIDs: ids, angle: bearing.id),
                               indices: indices, anchor: anchor, placement: fixed.refs[0] == corner ? .lowerLeft : .center,
                               width: span.value, height: rise.value, angle: angle, baseline: baseline, guideAlongWidth: alongWidth, clockwise: cross < 0))
        }
        return boxes
    }

    func relievedRectangles(in draft: SketchDraft) -> [RelievedRectangle] {
        var boxes: [RelievedRectangle] = []
        for size in draft.constraints where size.kind == .radius && size.refs.count == 1 {
            guard let first = size.refs[0].entityId, case .scalar(let radius) = size.value else { continue }
            let alongX = has(.horizontalAlignment, first.ref(.center), first.ref(.start))
            let tBone = alongX || has(.verticalAlignment, first.ref(.center), first.ref(.start))
            var profile: [CADID] = [], legs: [CADID] = [], arc = first
            for _ in 0..<4 {
                guard let side = nextJoined(arc), let next = nextJoined(side) else { break }
                if !tBone {
                    guard let a = mate(.coincident, arc.ref(.start), .end), let b = mate(.coincident, arc.ref(.end), .end) else { break }
                    legs += [a, b]
                }
                profile += [arc, side]; arc = next
            }
            guard arc == first, profile.count == 8 else { continue }
            let bottom = profile.removeLast(); profile.insert(bottom, at: 0)
            let vertical = has(.vertical, bottom.ref(.entity))
            let axis: SketchDraft.SlotAxis? = tBone ? (alongX == vertical ? .horizontal : .vertical) : nil
            let corners = SketchDraft.reliefCorners(profile, legs, tBoneAxis: axis), origin = corners[0]
            guard let bearing = baseline(bottom.ref(.entity), in: draft.entities),
                  let span = scalar(.distance, origin, corners[1]), let rise = scalar(.distance, origin, corners[3]) else { continue }
            let placement: SketchDraft.RectanglePlacement, reference: SketchRef
            if let diagonal = mate(.coincident, origin, .start), has(.coincident, corners[2], diagonal.ref(.end)) {
                placement = .center; reference = diagonal.ref(.entity); legs.append(diagonal)
            } else { placement = .lowerLeft; reference = origin }
            guard let fixed = point(.fixPoint, reference), let indices = unlockedIndices(profile + legs, in: draft),
                  indices.prefix(8).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.dropFirst(8).allSatisfy({ draft.entities[$0].construction && draft.entities[$0].curve.kind == .line }),
                  case .arc(_, _, _, let sweep) = draft.entities[indices[1]].curve else { continue }
            let turn = sweep < 0 ? -Double.pi : Double.pi
            let links = axis.map { SketchDraft.tBoneLinks(profile, axis: $0, vertical: vertical) } ?? SketchDraft.dogboneLinks(profile, legs, vertical: vertical)
            guard links.allSatisfy({ relation($0.0, $0.1) != nil }), profile.indices.allSatisfy({ i in
                let curve = draft.entities[indices[i]].curve
                if i.isMultiple(of: 2) { return curve.kind == .line }
                guard case .arc(_, _, _, let a) = curve else { return false }; return abs(a - turn) <= SketchSolver.angularTolerance
            }) else { continue }
            boxes.append(.init(dimensions: .init(anchor: fixed.id, width: span.id, height: rise.id, radius: size.id, edgeIDs: profile, angle: nil),
                               indices: indices, placement: placement, anchor: fixed.value, width: span.value, height: rise.value,
                               radius: radius, bearing: bearing, clockwise: sweep < 0, tBoneAxis: axis))
        }
        return boxes
    }

    func angledRoundedRectangles(in draft: SketchDraft) -> [AngledRoundedRectangle] {
        var boxes: [AngledRoundedRectangle] = []
        for frame in angledRectangles(in: draft, construction: true) {
            let guides = frame.dimensions.edgeIDs.map { $0.ref(.entity) }
            let edges = guides.compactMap { g in draft.constraints.first { $0.kind == .pointOnCurve && $0.refs.count == 2 && $0.refs[1] == g && $0.refs[0].role == .start }?.refs[0].entityId }
            guard edges.count == 4 else { continue }
            let corners = edges.compactMap { nextJoined($0) }
            guard corners.count == 4 else { continue }
            let first = corners[0].ref(.entity), ids = zip(edges, corners).flatMap { [$0.0, $0.1] }
            guard let indices = unlockedIndices(ids, in: draft), indices.allSatisfy({ draft.entities[$0].contributesToProfile }),
                  let size = scalar(.radius, first) else { continue }
            let quarter = frame.clockwise ? -Double.pi / 2 : Double.pi / 2
            guard edges.indices.allSatisfy({ i in
                guard draft.entities[indices[2 * i]].curve.kind == .line, case .arc(_, _, _, let turn) = draft.entities[indices[2 * i + 1]].curve,
                      abs(turn - quarter) <= SketchSolver.angularTolerance, has(.parallel, edges[i].ref(.entity), guides[i]) else { return false }
                return i == 0 || has(.equalRadius, first, corners[i].ref(.entity))
            }), ids.indices.allSatisfy({ i in
                let a = ids[i].ref(.end), b = ids[(i + 1) % 8].ref(.start); return has(.coincident, a, b) && has(.tangentAtJoin, a, b)
            }) else { continue }
            let box = frame.dimensions
            boxes.append(.init(dimensions: .init(anchor: box.anchor, width: box.width, height: box.height, radius: size.id, edgeIDs: ids, angle: box.angle),
                               frame: frame, indices: indices, radius: size.value))
        }
        return boxes
    }

    func guidedArcs(in draft: SketchDraft) -> [GuidedArc] {
        var arcs: [GuidedArc] = []
        for bearing in draft.constraints where bearing.kind == .angle && bearing.refs.count == 2 {
            let base = bearing.refs[0], first = bearing.refs[1]
            guard let a = base.entityId, let b = first.entityId, let arc = mate(.coincident, b.ref(.end), .start),
                  let c = mate(.angle, first, .entity), let baseline = baseline(base, in: draft.entities) else { continue }
            let origin = arc.ref(.center)
            guard let indices = unlockedIndices([arc, a, b, c], in: draft),
                  case .arc(_, _, _, let priorTurn) = draft.entities[indices[0]].curve,
                  indices.dropFirst().allSatisfy({ draft.entities[$0].construction && draft.entities[$0].curve.kind == .line }),
                  has(.equalLength, base, first), has(.midpoint, origin, base), has(.coincident, origin, b.ref(.start)),
                  has(.coincident, origin, c.ref(.start)), has(.coincident, c.ref(.end), arc.ref(.end)),
                  let anchor = point(.fixPoint, origin), let size = scalar(.radius, arc.ref(.entity)),
                  let turn = scalar(.angle, first, c.ref(.entity)), case .scalar(let startAngle) = bearing.value else { continue }
            arcs.append(.init(dimensions: .init(arc: arc, anchor: anchor.id, radius: size.id, startAngle: bearing.id, sweep: turn.id),
                              indices: indices, center: anchor.value, radius: size.value, bearing: startAngle, sweep: turn.value, baseline: baseline, clockwise: priorTurn < 0))
        }
        return arcs
    }

    func splinedShafts(in draft: SketchDraft) -> [SplinedShaft] {
        let teethRange = SketchDraft.splinedShaftTeethRange
        var shafts: [SplinedShaft] = []
        for anchor in draft.constraints where anchor.kind == .fixPoint && anchor.refs.count == 1 {
            guard anchor.refs[0].role == .center, let firstTip = anchor.refs[0].entityId, case .point(let center) = anchor.value,
                  let tip = scalar(.radius, firstTip.ref(.entity)), let firstGuide = mate(.coincident, firstTip.ref(.start), .start),
                  let span = scalar(.length, firstGuide.ref(.entity)) else { continue }
            var profile: [CADID] = [], current = firstTip
            repeat { profile.append(current); guard let next = nextJoined(current) else { break }; current = next }
            while current != firstTip && profile.count < 4 * teethRange.upperBound
            let teeth = profile.count / 4
            guard teethRange.contains(teeth), profile.count == teeth * 4, current == firstTip else { continue }
            let outward = profile.removeLast(); profile.insert(outward, at: 0)
            let guides = stride(from: 1, to: profile.count, by: 2).compactMap { mate(.coincident, profile[$0].ref(.start), .start) }
            guard guides.count == 2 * teeth, var indices = unlockedIndices(profile + guides, in: draft),
                  let root = scalar(.radius, profile[3].ref(.entity)), case .arc(_, _, _, let turn) = draft.entities[indices[1]].curve else { continue }
            let pitch = 2 * Double.pi / Double(teeth)
            guard profile.indices.allSatisfy({ i in
                let entity = draft.entities[indices[i]]
                guard entity.contributesToProfile else { return false }
                if i.isMultiple(of: 2) { return entity.curve.kind == .line }
                guard case .arc(_, _, _, let sweep) = entity.curve else { return false }; return sweep.sign == turn.sign && abs(sweep) < pitch
            }), indices.suffix(guides.count).allSatisfy({ draft.entities[$0].construction && draft.entities[$0].curve.kind == .line }),
                  SketchDraft.splineLinks(profile, guides).allSatisfy({ relation($0.0, $0.1) != nil }) else { continue }
            let base: Double, spanRef = firstGuide.ref(.entity); var angle: Double?, angleID: CADID?
            if let chord = baseline(spanRef, in: draft.entities) { base = chord - (turn < 0 ? -.pi / 2 : .pi / 2) }
            else {
                guard let b = indexedAngle(in: draft, origin: anchor.refs[0], width: spanRef, driven: outward.ref(.entity), excluding: indices) else { continue }
                indices.append(b.index); base = b.baseline; angle = b.angle; angleID = b.id
            }
            shafts.append(.init(dimensions: .init(anchor: anchor.id, rootRadius: root.id, tipRadius: tip.id, width: span.id, teeth: teeth, angle: angleID),
                                indices: indices, center: center, rootRadius: root.value, tipRadius: tip.value, width: span.value, baseline: base, angle: angle, clockwise: turn < 0))
        }
        return shafts
    }

    func keyways(in draft: SketchDraft) -> [Keyway] {
        var keys: [Keyway] = []
        for size in draft.constraints where size.kind == .radius && size.refs.count == 1 {
            guard let arc = size.refs[0].entityId, case .scalar(let radius) = size.value, let loop = closedLoop(from: arc, count: 4) else { continue }
            let first = loop[1], flat = loop[2], last = loop[3], origin = arc.ref(.center)
            guard let guide = mate(.coincident, origin, .start), has(.midpoint, guide.ref(.end), flat.ref(.entity)),
                  let anchor = point(.fixPoint, origin), let span = scalar(.length, flat.ref(.entity)), let reach = scalar(.length, guide.ref(.entity)),
                  var indices = unlockedIndices([first, flat, last, arc, guide], in: draft),
                  indices.prefix(4).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  indices.prefix(3).allSatisfy({ draft.entities[$0].curve.kind == .line }),
                  case .arc(_, _, let start, let turn) = draft.entities[indices[3]].curve, abs(turn) > .pi,
                  draft.entities[indices[4]].construction, case .line(let a, let b) = draft.entities[indices[4]].curve,
                  simd_dot(SketchGeometry2D.unitDirection(start + turn / 2), b - a) < 0 else { continue }
            let reachRef = guide.ref(.entity), spanRef = flat.ref(.entity), direction: SketchDraft.KeywayDirection; var angleID: CADID?
            if let axis = baseline(reachRef, in: draft.entities) {
                let vertical = has(.vertical, reachRef), kind: SketchConstraint.Kind = vertical ? .vertical : .horizontal
                guard has(vertical ? .horizontal : .vertical, spanRef), has(kind, first.ref(.entity)), has(kind, last.ref(.entity)) else { continue }
                direction = .fixed(SketchRotation(angle: axis, pivot: .zero).x)
            } else {
                guard has(.parallel, reachRef, first.ref(.entity)), has(.parallel, reachRef, last.ref(.entity)), has(.perpendicular, reachRef, spanRef),
                      let b = indexedAngle(in: draft, origin: origin, width: spanRef, driven: reachRef, excluding: indices) else { continue }
                indices.append(b.index); direction = .angled(b.angle, baseline: b.baseline); angleID = b.id
            }
            keys.append(.init(dimensions: .init(anchor: anchor.id, radius: size.id, width: span.id, offset: reach.id, angle: angleID),
                              indices: indices, center: anchor.value, direction: direction, radius: radius, width: span.value, offset: reach.value, clockwise: turn < 0))
        }
        return keys
    }

    func belts(in draft: SketchDraft) -> [Belt] {
        var belts: [Belt] = []
        for anchor in draft.constraints where anchor.kind == .fixPoint && anchor.refs.count == 1 {
            let origin = anchor.refs[0]
            guard origin.role == .center, let first = origin.entityId, case .point(let center) = anchor.value,
                  let guide = mate(.coincident, origin, .start), let axis = baseline(guide.ref(.entity), in: draft.entities),
                  let loop = closedLoop(from: first, count: 4, tangent: true) else { continue }
            let out = loop[1], second = loop[2], back = loop[3]
            guard has(.coincident, second.ref(.center), guide.ref(.end)), let reach = scalar(.length, guide.ref(.entity)),
                  let a = scalar(.radius, first.ref(.entity)), let b = scalar(.radius, second.ref(.entity)),
                  let indices = unlockedIndices([out, second, back, first, guide], in: draft),
                  draft.entities[indices[4]].construction, indices.prefix(4).allSatisfy({ draft.entities[$0].contributesToProfile }),
                  draft.entities[indices[0]].curve.kind == .line, draft.entities[indices[2]].curve.kind == .line,
                  case .arc(_, _, let start, let turn) = draft.entities[indices[3]].curve,
                  case .arc(_, _, let farStart, let farTurn) = draft.entities[indices[1]].curve,
                  turn.sign == farTurn.sign, cos(start + turn / 2 - axis) < 0, cos(farStart + farTurn / 2 - axis) > 0 else { continue }
            belts.append(.init(dimensions: .init(anchor: anchor.id, firstRadius: a.id, secondRadius: b.id, centerDistance: reach.id),
                               indices: indices, center: center, normal: SketchRotation(angle: axis, pivot: .zero).x,
                               firstRadius: a.value, secondRadius: b.value, distance: reach.value, clockwise: turn < 0))
        }
        return belts
    }

    func keyholes(in draft: SketchDraft) -> [Keyhole] {
        var keys: [Keyhole] = []
        for size in draft.constraints where size.kind == .radius && size.refs.count == 1 {
            guard let head = size.refs[0].entityId, case .scalar(let radius) = size.value, let loop = closedLoop(from: head, count: 4) else { continue }
            let first = loop[1], cap = loop[2], last = loop[3], origin = head.ref(.center), end = cap.ref(.center)
            guard let guide = mate(.coincident, origin, .start), has(.coincident, end, guide.ref(.end)),
                  let diameter = mate(.coincident, cap.ref(.start), .start), has(.coincident, cap.ref(.end), diameter.ref(.end)),
                  let anchor = point(.fixPoint, origin), let span = scalar(.length, diameter.ref(.entity)), let reach = scalar(.length, guide.ref(.entity)),
                  let indices = unlockedIndices([first, cap, last, head, guide, diameter], in: draft),
                  indices.prefix(4).allSatisfy({ draft.entities[$0].contributesToProfile }), indices.suffix(2).allSatisfy({ draft.entities[$0].construction }),
                  draft.entities[indices[0]].curve.kind == .line, draft.entities[indices[2]].curve.kind == .line, draft.entities[indices[5]].curve.kind == .line,
                  case .line(let a, let b) = draft.entities[indices[4]].curve,
                  case .arc(_, _, let start, let turn) = draft.entities[indices[3]].curve, abs(turn) > .pi,
                  case .arc(_, _, _, let sweep) = draft.entities[indices[1]].curve, sweep.sign == turn.sign else { continue }
            let reachRef = guide.ref(.entity), vertical = has(.vertical, reachRef), axis: SketchConstraint.Kind = vertical ? .vertical : .horizontal
            guard has(axis, reachRef), has(vertical ? .horizontal : .vertical, diameter.ref(.entity)), has(axis, first.ref(.entity)),
                  has(axis, last.ref(.entity)), has(vertical ? .horizontalAlignment : .verticalAlignment, end, cap.ref(.start)) else { continue }
            let normal = vertical ? Point2(0, b.y > a.y ? 1 : -1) : Point2(b.x > a.x ? 1 : -1, 0)
            guard simd_dot(SketchGeometry2D.unitDirection(start + turn / 2), normal) < 0 else { continue }
            keys.append(.init(dimensions: .init(anchor: anchor.id, radius: size.id, width: span.id, centerDistance: reach.id),
                              indices: indices, center: anchor.value, normal: normal, radius: radius, width: span.value, centerDistance: reach.value, clockwise: turn < 0))
        }
        return keys
    }

    func seedShaftFlats(in draft: inout SketchDraft) throws {
        for length in draft.constraints where length.kind == .length && length.refs.count == 1 {
            guard let guide = length.refs[0].entityId, let idx = positions[guide], draft.entities[idx].construction,
                  case .line(let p, let q) = draft.entities[idx].curve, case .scalar(let offset) = length.value else { continue }
            let horizontal = has(.vertical, length.refs[0]), alignment: SketchConstraint.Kind = horizontal ? .horizontalAlignment : .verticalAlignment
            let normal = horizontal ? Point2(0, q.y > p.y ? 1 : -1) : Point2(q.x > p.x ? 1 : -1, 0)
            guard let chord = mate(alignment, guide.ref(.end), .start), let arc = nextJoined(chord), let arcIndex = positions[arc],
                  let following = nextJoined(arc), case .arc(_, _, _, let turn) = draft.entities[arcIndex].curve,
                  let radius = scalar(.radius, arc.ref(.entity))?.value else { continue }
            let origin = arc.ref(.center)
            guard let center = point(.fixPoint, origin)?.value else { continue }
            func linked(_ spoke: CADID, _ line: CADID) -> Bool {
                guard let s = positions[spoke], let l = positions[line], draft.entities[s].construction,
                      draft.entities[s].curve.kind == .line, draft.entities[l].curve.kind == .line else { return false }
                return has(.coincident, origin, spoke.ref(.start)) && has(horizontal ? .vertical : .horizontal, spoke.ref(.entity))
                    && has(horizontal ? .horizontal : .vertical, line.ref(.entity)) && has(alignment, spoke.ref(.end), line.ref(.start))
            }
            guard linked(guide, chord) else { continue }
            var loop = [chord, arc], guides = [guide]
            if following == chord { guard abs(turn) > .pi else { continue } }
            else {
                guard let opposite = mate(.equalLength, guide.ref(.entity), .entity), linked(opposite, following),
                      let otherArc = nextJoined(following), nextJoined(otherArc) == chord,
                      let otherIdx = positions[otherArc], case .arc(_, _, _, let otherTurn) = draft.entities[otherIdx].curve,
                      abs(turn) < .pi, abs(otherTurn) < .pi, otherTurn.sign == turn.sign,
                      let oppIdx = positions[opposite], case .line(let u, let v) = draft.entities[oppIdx].curve,
                      simd_dot(v - u, normal) < 0, has(.equalRadius, arc.ref(.entity), otherArc.ref(.entity)),
                      has(.concentric, arc.ref(.entity), otherArc.ref(.entity)) else { continue }
                loop += [following, otherArc]; guides.append(opposite)
            }
            guard let indices = unlockedIndices(loop + guides, in: draft) else { continue }
            let curves = try draft.shaftCurves(center: center, radius: radius, flatOffset: offset, normal: normal, doubleFlat: guides.count == 2, clockwise: turn < 0)
            draft.assignCurves(curves.profile + curves.guides, at: indices)
        }
    }

    func seedArcSlots(in result: inout SketchDraft) throws {
        let entities = result.entities
        for bearing in result.constraints where bearing.kind == .angle && bearing.refs.count == 2 {
            let base = bearing.refs[0], first = bearing.refs[1]
            guard let a = base.entityId, let b = first.entityId, let baseline = baseline(base, in: entities),
                  has(.equalLength, base, first), let c = mate(.angle, first, .entity) else { continue }
            let origin = b.ref(.start)
            guard has(.midpoint, origin, base), has(.coincident, origin, c.ref(.start)),
                  let center = point(.fixPoint, origin)?.value, let pathRadius = scalar(.length, first)?.value,
                  case .scalar(let startAngle) = bearing.value, let sweep = scalar(.angle, first, c.ref(.entity))?.value,
                  let outer = mate(.coincident, origin, .center), let inner = mate(.concentric, outer.ref(.entity), .entity),
                  let near = mate(.coincident, b.ref(.end), .center), let far = mate(.coincident, c.ref(.end), .center),
                  let radius = scalar(.radius, near.ref(.entity))?.value else { continue }
            let loop = [outer, far, inner, near]
            guard let indices = unlockedIndices(loop + [a, b, c], in: result),
                  case .arc(_, _, _, let priorTurn) = entities[indices[0]].curve,
                  indices.suffix(3).allSatisfy({ entities[$0].construction && entities[$0].curve.kind == .line }),
                  loop.indices.allSatisfy({ i in
                      guard case .arc(_, _, _, let turn) = entities[indices[i]].curve, (turn.sign != priorTurn.sign) == (i == 2) else { return false }
                      let a = loop[i].ref(.end), b = loop[(i + 1) % loop.count].ref(.start); return has(.coincident, a, b) && has(.tangentAtJoin, a, b)
                  }) else { continue }
            result.assignCurves(try result.guidedArcCurves(center: center, pathRadius: pathRadius, slotRadius: radius,
                                                           startAngle: startAngle, sweep: sweep, baseline: baseline, clockwise: priorTurn < 0), at: indices)
        }
    }
}

// MARK: - Pre-Indexed Constraint System & Direct Parameter-Vector Evaluation

private struct ConstraintSpec {
    let index: Int, id: CADID, kind: SketchConstraint.Kind
    let e0: Int, e1: Int, e2: Int, r0: SketchRef.Role, r1: SketchRef.Role, r2: SketchRef.Role
    let dimension: Double, fixedPoint: Point2, lineTangencySign: Double
    let lineTangencyLineFirst: Bool, isCurveCurveTangency: Bool
}

private struct Equations {
    let draft: SketchDraft, scale: Double, coordinateLimit: Double, scaledLimit: Double
    let variables: [Double], steps: [Double], positions: [CADID: Int], offsets: [Int]
    private let drivenRadiiByEntity: [Double?], isLockedByEntity: [Bool]
    private let specs: [ConstraintSpec], validationError: SketchError?, topology: ConstraintTopology
    private var freeDiagonalAxes: [Int: Int] = [:], alternateEnclosures: [CADID: Bool] = [:]
    var preservesLineTangencySide = true
    var hasLineTangency: Bool { topology.hasLineTangency }

    init(_ draft: SketchDraft) {
        self.draft = draft
        let coordinates = draft.entities.flatMap { e -> [Point2] in
            if case .spline(let a, let b, let c, let d) = e.curve { return [a, b, c, d] }; return e.curve.points
        }
        scale = coordinates.first.map { h in max(1, simd_length(coordinates.reduce(h, simd_max) - coordinates.reduce(h, simd_min))) } ?? 1
        coordinateLimit = draft.coordinateSpace.coordinateLimit; scaledLimit = coordinateLimit / scale

        var data: [Double] = [], steps: [Double] = [], offsets: [Int] = [], positions: [CADID: Int] = [:]
        for (index, entity) in draft.entities.enumerated() {
            positions[entity.id] = index; offsets.append(data.count)
            switch entity.curve {
            case .point(let p): data += [p.x / scale, p.y / scale]; steps += [1e-7, 1e-7]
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
                for pt in [a, b, c, d] { data += [pt.x / scale, pt.y / scale] }
                steps += Array(repeating: min(1e-7, simd_distance(a, d) / scale * 1e-4), count: 8)
            }
        }
        variables = data; self.steps = steps; self.positions = positions; self.offsets = offsets
        let topology = ConstraintTopology(draft, positions: positions)
        self.topology = topology
        drivenRadiiByEntity = draft.entities.map { topology.drivenRadii[$0.id] }
        isLockedByEntity = draft.entities.map { topology.lockedCurves.contains($0.id) }

        var specs: [ConstraintSpec] = [], firstError: SketchError?
        specs.reserveCapacity(draft.constraints.count)
        let invalid = SketchError.invalid("Select geometry compatible with the constraint.")
        func resolve(_ ref: SketchRef) -> Int? { ref == .origin ? -1 : ref.entityId.flatMap { positions[$0] } }
        func hasPoint(_ e: Int, _ r: SketchRef.Role) -> Bool { e == -1 ? r == .origin : draft.entities[e].curve.point(r) != nil }
        func isLine(_ e: Int, _ r: SketchRef.Role) -> Bool { e >= 0 && r == .entity && draft.entities[e].curve.kind == .line }
        func isRound(_ e: Int, _ r: SketchRef.Role) -> Bool { e >= 0 && r == .entity && draft.entities[e].curve.radius != nil }
        func hasCenter(_ e: Int, _ r: SketchRef.Role) -> Bool { e == -1 ? r == .origin : ((r == .entity || r == .center) && draft.entities[e].curve.point(.center) != nil) }

        for (idx, constraint) in draft.constraints.enumerated() where firstError == nil {
            let kind = constraint.kind, refs = constraint.refs
            guard refs.count == kind.referenceCount else { firstError = invalid; break }
            var dimension = 0.0, fixedPoint = Point2.zero
            if kind.hasScalar {
                guard case .scalar(let value) = constraint.value else { firstError = .invalid("Enter a finite driving dimension."); break }
                do { try kind.validateScalar(value); dimension = value } catch let error as SketchError { firstError = error; break } catch { firstError = invalid; break }
            } else if kind != .fixPoint && constraint.value != nil { firstError = invalid; break }

            guard let e0 = resolve(refs[0]) else { firstError = invalid; break }
            let e1: Int, e2: Int
            if refs.count >= 2 { guard let v = resolve(refs[1]) else { firstError = invalid; break }; e1 = v } else { e1 = -2 }
            if refs.count >= 3 { guard let v = resolve(refs[2]) else { firstError = invalid; break }; e2 = v } else { e2 = -2 }
            let r0 = refs[0].role, r1 = refs.count >= 2 ? refs[1].role : .origin, r2 = refs.count >= 3 ? refs[2].role : .origin
            var tangencySign = 1.0, lineFirst = false, curveCurve = false, ok = true

            switch kind {
            case .coincident, .distance: ok = hasPoint(e0, r0) && hasPoint(e1, r1)
            case .concentric: ok = hasCenter(e0, r0) && hasCenter(e1, r1)
            case .horizontal, .vertical, .length: ok = isLine(e0, r0)
            case .parallel, .perpendicular, .equalLength, .angle: ok = isLine(e0, r0) && isLine(e1, r1)
            case .radius: ok = isRound(e0, r0)
            case .equalRadius: ok = isRound(e0, r0) && isRound(e1, r1)
            case .horizontalAlignment, .verticalAlignment, .horizontalDistance, .verticalDistance: ok = refs[0] != refs[1] && hasPoint(e0, r0) && hasPoint(e1, r1)
            case .midpoint: ok = hasPoint(e0, r0) && isLine(e1, r1)
            case .symmetricPoints: ok = SketchConstraint.validSymmetricPointReferences(refs) && hasPoint(e0, r0) && hasPoint(e1, r1) && isLine(e2, r2)
            case .pointOnCurve:
                let k1 = e1 >= 0 ? draft.entities[e1].curve.kind : .point
                ok = refs[0].entityId != refs[1].entityId && r1 == .entity && hasPoint(e0, r0) && (k1 == .line || k1 == .circle || k1 == .arc)
            case .tangentAtJoin: ok = e0 >= 0 && e1 >= 0 && SketchConstraint.supportsTangentJoin(draft.entities[e0].curve.kind, draft.entities[e1].curve.kind)
            case .tangent, .tangentInside:
                if refs[0] == refs[1] || r0 != .entity || r1 != .entity || e0 < 0 || e1 < 0 { ok = false }
                else if isRound(e0, r0) && isRound(e1, r1) { curveCurve = true }
                else if kind == .tangentInside { ok = false }
                else if (isLine(e0, r0) && isRound(e1, r1)) || (isRound(e0, r0) && isLine(e1, r1)) {
                    lineFirst = isLine(e0, r0)
                    let straight = lineFirst ? e0 : e1, round = lineFirst ? e1 : e0
                    if case .line(let a, let b) = draft.entities[straight].curve, let seed = draft.entities[round].curve.point(.center) {
                        tangencySign = SketchGeometry2D.cross(b - a, seed - a) / max(1e-12, simd_length(b - a)) < 0 ? -1.0 : 1.0
                    } else { ok = false }
                } else { ok = false }
            case .fixPoint:
                if case .point(let pos) = constraint.value, draft.coordinateSpace.contains(pos),
                   (r0 == .entity ? isLine(e0, r0) : hasPoint(e0, r0)) { fixedPoint = pos } else { ok = false }
            case .lockCurve:
                let k0 = e0 >= 0 ? draft.entities[e0].curve.kind : .point
                ok = r0 == .entity && e0 >= 0 && (k0 == .spline || k0 == .circle || k0 == .arc)
            }
            guard ok else { firstError = invalid; break }
            specs.append(ConstraintSpec(index: idx, id: constraint.id, kind: kind, e0: e0, e1: e1, e2: e2, r0: r0, r1: r1, r2: r2,
                                        dimension: dimension, fixedPoint: fixedPoint, lineTangencySign: tangencySign,
                                        lineTangencyLineFirst: lineFirst, isCurveCurveTangency: curveCurve))
        }
        self.specs = specs; validationError = firstError
    }

    private func knownTangentRadii(_ a: CADID?, _ b: CADID?) -> (Double, Double)? {
        guard let a, let b, let ra = topology.tangentRadii[a], let rb = topology.tangentRadii[b] else { return nil }; return (ra, rb)
    }

    private func writePoint(_ offset: Int, _ pt: Point2, into values: inout [Double]) {
        values[offset] = pt.x / scale; values[offset + 1] = pt.y / scale
    }

    func withDrivenRadii(_ values: [Double]) -> [Double] {
        var result = values
        for (id, radius) in topology.drivenRadii {
            guard let idx = positions[id], draft.entities[idx].curve.radius != nil else { continue }
            let off = offsets[idx] + 2, scaled = radius / scale
            if result[off] != scaled { result[off] = scaled }
        }
        return result
    }

    func withSolvedLimits(_ values: [Double]) -> [Double] {
        var result = withDrivenRadii(values)
        let tolerance = SketchSolver.linearTolerance / scale
        for index in draft.entities.indices {
            let start = offsets[index]
            let count = switch draft.entities[index].curve.kind { case .line: 4; case .point, .circle, .arc: 2; case .spline: 8 }
            for off in start..<(start + count) {
                let excess = abs(result[off]) - scaledLimit
                if excess > 0 && excess <= tolerance { result[off] = result[off].sign == .minus ? -scaledLimit : scaledLimit }
            }
        }
        return withLockedCurves(result)
    }

    private func variableRange(for entity: Int) -> Range<Int> {
        offsets[entity]..<(entity + 1 < offsets.count ? offsets[entity + 1] : variables.count)
    }

    func applyLockedCurves(to values: inout [Double]) {
        guard !topology.lockedCurves.isEmpty else { return }
        for id in topology.lockedCurves {
            guard let entity = positions[id] else { continue }
            for i in variableRange(for: entity) where values[i] != variables[i] { values[i] = variables[i] }
        }
    }

    func withLockedCurves(_ values: [Double]) -> [Double] {
        guard !topology.lockedCurves.isEmpty else { return values }
        var result = values; applyLockedCurves(to: &result); return result
    }

    // MARK: - Direct Parameter-Vector Geometry Readers

    @inline(__always)
    func curve(at position: Int, from values: [Double]) -> Curve {
        if isLockedByEntity[position] {
            var unchanged = true
            for i in variableRange(for: position) where values[i] != variables[i] { unchanged = false; break }
            if unchanged { return draft.entities[position].curve }
        }
        let index = offsets[position]
        @inline(__always) func coord(_ s: Double) -> Double {
            abs(s) == scaledLimit ? (s.sign == .minus ? -coordinateLimit : coordinateLimit) : s * scale
        }
        @inline(__always) func pt(_ i: Int) -> Point2 { Point2(coord(values[i]), coord(values[i + 1])) }
        @inline(__always) func rad(_ s: Double) -> Double {
            if let driven = drivenRadiiByEntity[position], s == driven / scale { return driven }; return s * scale
        }
        switch draft.entities[position].curve {
        case .point: return .point(pt(index))
        case .line: return .line(pt(index), pt(index + 2))
        case .circle: return .circle(center: pt(index), radius: rad(values[index + 2]))
        case .arc: return .arc(center: pt(index), radius: rad(values[index + 2]), startAngle: values[index + 3], sweep: values[index + 4])
        case .spline: return .spline(start: pt(index), control1: pt(index + 2), control2: pt(index + 4), end: pt(index + 6))
        }
    }

    func unpack(_ values: [Double]) -> SketchDraft {
        var result = draft
        for position in result.entities.indices { result.entities[position].curve = curve(at: position, from: values) }
        return result
    }

    // MARK: - Branch Seeders

    func seededCurveIncidences(from values: [Double]) -> [Double]? {
        guard !topology.pointOnCurveIndices.isEmpty else { return nil }
        var seeded = values
        func move(_ ref: SketchRef, to dest: Point2) -> Bool {
            guard draft.coordinateSpace.contains(dest), let id = ref.entityId, let idx = positions[id],
                  !reachable(from: ref, through: topology.centerLinks).contains(where: { topology.fixedPoints[$0] != nil }) else { return false }
            if ref.role == .center { writePoint(offsets[idx], dest, into: &seeded); return true }
            return seedDraggedPoint(SketchSolver.Drag(ref, to: dest), into: &seeded)
        }
        for index in topology.pointOnCurveIndices {
            let refs = draft.constraints[index].refs
            let p: Point2? = refs[0] == .origin ? .zero : refs[0].entityId.flatMap { positions[$0] }.flatMap { curve(at: $0, from: values).point(refs[0].role) }
            guard let p, let id = refs[1].entityId, let curveIndex = positions[id] else { continue }
            let c = curve(at: curveIndex, from: values)
            guard let center = c.point(.center), let radius = c.radius else { continue }
            let delta = p - center, atCenter = simd_length(delta) <= 1e-10, seedBearing: Double
            switch c {
            case .arc(_, _, let start, let sweep):
                let middle = start + sweep / 2, fromMiddle = (atan2(delta.y, delta.x) - middle).remainder(dividingBy: 2 * .pi)
                if atCenter { seedBearing = middle }
                else { guard abs(abs(fromMiddle) - .pi) <= 1e-8 else { continue }; seedBearing = middle + (fromMiddle < 0 ? -1 : 1) * abs(sweep) / 2 }
            case .circle: guard atCenter else { continue }; seedBearing = 0
            default: continue
            }
            let dest = center + radius * SketchGeometry2D.unitDirection(seedBearing)
            if !move(refs[0], to: dest) { _ = move(id.ref(.center), to: center - (dest - p)) }
        }
        return seeded == values ? nil : seeded
    }

    func seededArcJoints(from values: [Double]) -> [Double]? {
        guard !topology.drivenRadii.isEmpty else { return nil }
        var result = values
        func moveLineEnd(_ line: SketchRef, to arc: SketchRef) {
            guard arc.role.isEndpoint, let arcID = arc.entityId, let arcIndex = positions[arcID],
                  case .arc(_, let prior, _, _) = draft.entities[arcIndex].curve,
                  let driven = topology.drivenRadii[arcID], driven != prior,
                  let pt = curve(at: arcIndex, from: values).point(arc.role) else { return }
            seedLineEndpoint(line, at: pt, into: &result)
        }
        for c in draft.constraints where c.kind == .coincident && c.refs.count == 2 {
            moveLineEnd(c.refs[0], to: c.refs[1]); moveLineEnd(c.refs[1], to: c.refs[0])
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
            let c = draft.constraints[index]
            guard case .scalar(let target) = c.value, SketchConstraint.linearDimensionRange.contains(target) else { continue }
            for (pin, tip) in [(c.refs[0], c.refs[1]), (c.refs[1], c.refs[0])] {
                let pinned = reachable(from: pin, through: topology.linkageLinks), moving = reachable(from: tip, through: topology.linkageLinks)
                let fixed = Set(pinned.compactMap { topology.fixedPoints[$0] })
                guard fixed.count == 1, let anchor = fixed.first, !moving.contains(where: { topology.fixedPoints[$0] != nil }),
                      let priorTip = draft.point(tip), abs(simd_distance(anchor, priorTip) - target) > 8 * max(target.ulp, anchor.x.ulp, anchor.y.ulp) else { continue }
                let tipEnds = lineEnds(in: moving)
                for base in lineEnds(in: pinned) {
                    guard let id = base.entityId, let a = topology.lineLengths[id], let axis = topology.lineAxes[id] else { continue }
                    let baseJoint = id.ref(base.role.oppositeEndpoint)
                    guard let priorJoint = draft.point(baseJoint) else { continue }
                    let joined = reachable(from: baseJoint, through: topology.linkageLinks)
                    for arm in tipEnds {
                        guard let armID = arm.entityId, armID != id, let b = topology.lineLengths[armID],
                              joined.contains(armID.ref(arm.role.oppositeEndpoint)), target > abs(a - b), target < a + b else { continue }
                        var direction = Point2.zero; direction[axis] = priorJoint[axis] < anchor[axis] ? -1 : 1
                        let normal = SketchGeometry2D.perp(direction), axial = ((target - b) * (target + b) + a * a) / (2 * a)
                        let height = sqrt(max(0, (target - axial) * (target + axial)))
                        let priorSide = simd_dot(priorTip - anchor, normal) < 0 ? -1.0 : 1.0
                        let joint = anchor + a * direction, dest = anchor + axial * direction + (mirrored ? -priorSide : priorSide) * height * normal
                        guard draft.coordinateSpace.contains(joint), draft.coordinateSpace.contains(dest) else { continue }
                        for (refs, pt) in [(pinned, anchor), (joined, joint), (moving, dest)] {
                            for reference in refs { seedLineEndpoint(reference, at: pt, into: &result) }
                        }
                    }
                }
            }
        }
        return result == values ? nil : result
    }

    private func seedLineEndpoint(_ ref: SketchRef, at pt: Point2, into values: inout [Double]) {
        guard let offset = lineEndpointOffset(ref), draft.coordinateSpace.contains(pt) else { return }
        writePoint(offset, pt, into: &values)
    }

    private func lineEndpointOffset(_ ref: SketchRef) -> Int? {
        guard ref.role.isEndpoint, let id = ref.entityId, let idx = positions[id], draft.entities[idx].curve.kind == .line else { return nil }
        return offsets[idx] + (ref.role == .end ? 2 : 0)
    }

    mutating func seededAlignedDimensions(from values: [Double], includeDiagonals: Bool) throws -> [Double]? {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound, diagonals = includeDiagonals ? topology.distanceIndices : []
        guard !topology.minimumLengthIndices.isEmpty || !diagonals.isEmpty else { return nil }
        var seeded = values
        func group(_ ref: SketchRef, on axis: Int) -> Set<SketchRef> { reachable(from: ref, through: topology.axisLinks[axis]) }
        func axisGroups(_ ref: SketchRef) -> [Set<SketchRef>] { [group(ref, on: 0), group(ref, on: 1)] }
        func placeSide(_ group: Set<SketchRef>, at coordinate: Double, on axis: Int) {
            for ep in group { if let offset = lineEndpointOffset(ep) { seeded[offset + axis] = coordinate } }
        }
        func seedSide(from pinned: Set<SketchRef>, to moving: Set<SketchRef>, axis: Int, anchor: Double, displacement: Double) {
            let pinnedCoord = anchor / scale, stored = pinnedCoord * scale
            var coord = (stored + displacement) / scale
            if abs(coord * scale - stored) < minimum { coord = displacement > 0 ? coord.nextUp : coord.nextDown }
            guard abs(coord * scale) <= coordinateLimit else { return }
            placeSide(pinned, at: pinnedCoord, on: axis); placeSide(moving, at: coord, on: axis)
        }
        for index in topology.minimumLengthIndices {
            guard let id = draft.constraints[index].refs.first?.entityId, let eIdx = positions[id], let axis = topology.lineAxes[id],
                  case .line(let a, let b) = draft.entities[eIdx].curve else { continue }
            let delta = b[axis] - a[axis]
            guard abs(abs(delta) - minimum) > 2 * max(a[axis].ulp, b[axis].ulp) else { continue }
            let starts = group(id.ref(.start), on: axis), ends = group(id.ref(.end), on: axis)
            let fixedStart = starts.compactMap { topology.fixedPoints[$0]?[axis] }.min(), fixedEnd = ends.compactMap { topology.fixedPoints[$0]?[axis] }.min()
            let width = delta.sign == .minus ? -minimum : minimum
            switch (fixedStart, fixedEnd) {
            case (let v?, nil): seedSide(from: starts, to: ends, axis: axis, anchor: v, displacement: width)
            case (nil, let v?): seedSide(from: ends, to: starts, axis: axis, anchor: v, displacement: -width)
            default: continue
            }
        }
        func alignedSides(from first: Set<SketchRef>, to second: Set<SketchRef>, axis: Int) -> Set<CADID> {
            Set(first.compactMap { ref in
                guard let id = ref.entityId, lineEndpointOffset(ref) != nil, topology.lineAxes[id] == axis,
                      second.contains(id.ref(ref.role.oppositeEndpoint)) else { return nil }; return id
            })
        }
        if includeDiagonals, !topology.minimumLengthIndices.isEmpty {
            for c in draft.constraints {
                let diag: SketchRef, fixed: SketchRef
                switch (c.kind, c.refs.count) {
                case (.fixPoint, 1): diag = c.refs[0]; fixed = diag
                case (.midpoint, 2): diag = c.refs[1]; fixed = c.refs[0]
                default: continue
                }
                guard diag.role == .entity, let center = topology.fixedPoints[fixed], let id = diag.entityId,
                      let idx = positions[id], case .line(let a, let b) = draft.entities[idx].curve else { continue }
                let starts = axisGroups(id.ref(.start)), ends = axisGroups(id.ref(.end))
                let spans = (0..<2).compactMap { axis -> Double? in
                    guard starts[axis].isDisjoint(with: ends[axis]), starts[axis].union(ends[axis]).allSatisfy({ topology.fixedPoints[$0] == nil }) else { return nil }
                    let mags = Set(alignedSides(from: starts[axis], to: ends[axis], axis: axis).compactMap { topology.lineLengths[$0] })
                    guard mags.count == 1, let mag = mags.first else { return nil }
                    return b[axis] < a[axis] ? -mag : mag
                }
                guard spans.count == 2, spans.contains(where: { abs($0) == minimum }) else { continue }
                for axis in 0..<2 {
                    let half = spans[axis] / 2, start = (center[axis] - half) / scale
                    var end = (center[axis] + half) / scale
                    if abs(end * scale - start * scale) < minimum { end = half > 0 ? end.nextUp : end.nextDown }
                    guard abs(start * scale) <= coordinateLimit, abs(end * scale) <= coordinateLimit else { continue }
                    placeSide(starts[axis], at: start, on: axis); placeSide(ends[axis], at: end, on: axis)
                }
            }
        }
        for index in diagonals {
            let diagonal = draft.constraints[index]
            guard case .scalar(let distance) = diagonal.value, SketchConstraint.linearDimensionRange.contains(distance) else { continue }
            for (first, second) in [(diagonal.refs[0], diagonal.refs[1]), (diagonal.refs[1], diagonal.refs[0])] {
                let starts = axisGroups(first), ends = axisGroups(second)
                let anchors = (0..<2).compactMap { axis in starts[axis].compactMap { topology.fixedPoints[$0]?[axis] }.min() }
                guard anchors.count == 2, ends.allSatisfy({ $0.allSatisfy { topology.fixedPoints[$0] == nil } }),
                      let a = draft.point(first), let b = draft.point(second) else { continue }
                let sides = (0..<2).map { alignedSides(from: starts[$0], to: ends[$0], axis: $0) }
                guard sides.allSatisfy({ !$0.isEmpty }) else { continue }
                let driven = sides.enumerated().flatMap { axis, ids in ids.compactMap { topology.lineLengths[$0].map { (axis, $0) } } }
                guard driven.count == 1, let (knownAxis, known) = driven.first else { continue }
                guard distance >= hypot(known, minimum) else { throw SketchError.invalid("This point distance would make an aligned side shorter than 0.001 mm.") }
                freeDiagonalAxes[index] = 1 - knownAxis
                let unknown = max(minimum, sqrt((distance - known) * (distance + known)))
                for axis in 0..<2 {
                    seedSide(from: starts[axis], to: ends[axis], axis: axis, anchor: anchors[axis],
                             displacement: (b[axis] < a[axis] ? -1.0 : 1.0) * (axis == knownAxis ? known : unknown))
                }
            }
        }
        return seeded == values ? nil : seeded
    }

    func rankRowOverrides(_ values: [Double], in residual: Residual) -> [Int: [Int: Double]] {
        var rows: [Int: [Int: Double]] = [:]
        for (index, axis) in freeDiagonalAxes {
            let refs = draft.constraints[index].refs, columns = refs.map { lineEndpointOffset($0).map { $0 + axis } }
            guard zip(refs, columns).allSatisfy({ $0.0 == .origin || $0.1 != nil }) else { continue }
            let delta = (columns[1].map { values[$0] } ?? 0) - (columns[0].map { values[$0] } ?? 0)
            var row: [Int: Double] = [:]
            if delta != 0 {
                let sign = delta < 0 ? -1.0 : 1.0
                if let first = columns[0] { row[first] = -sign }
                if let second = columns[1] { row[second, default: 0] += sign }
            }
            rows[residual.constraintRows[index].lowerBound] = row
        }
        for index in topology.axisDistanceIndices {
            guard let proj = fixedArcProjection(draft.constraints[index]), proj.isExtremum else { continue }
            let start = offsets[proj.entity]
            var row = [start + 3: 1.0]; if proj.role == .end { row[start + 4] = 1 }
            rows[residual.constraintRows[index].lowerBound] = row
        }
        return rows
    }

    private struct FixedArcProjection { let entity: Int, axis: Int, role: SketchRef.Role, displacement: Double, radius: Double, isExtremum: Bool }

    private func fixedArcProjection(_ constraint: SketchConstraint) -> FixedArcProjection? {
        guard let axis = constraint.kind.distanceAxis, case .scalar(let value) = constraint.value else { return nil }
        func fixedPoint(_ ref: SketchRef) -> Point2? {
            if let fixed = topology.fixedPoints[ref] { return fixed }
            let known = reachable(from: ref, through: topology.centerLinks).compactMap { topology.fixedPoints[$0] }
            guard let pt = known.first, known.allSatisfy({ $0 == pt }) else { return nil }; return pt
        }
        for moving in [1, 0] {
            let endpoint = constraint.refs[moving]
            guard endpoint.role.isEndpoint, let id = endpoint.entityId, !topology.lockedCurves.contains(id),
                  let entity = positions[id], draft.entities[entity].curve.kind == .arc,
                  let radius = topology.drivenRadii[id], let center = fixedPoint(id.ref(.center)),
                  let other = fixedPoint(constraint.refs[1 - moving]) else { continue }
            let target = other[axis] + (moving == 1 ? value : -value), delta = target - center[axis]
            let roundoff = 8 * max(target.ulp, center[axis].ulp, radius.ulp)
            guard abs(delta) <= radius + roundoff else { continue }
            return FixedArcProjection(entity: entity, axis: axis, role: endpoint.role, displacement: min(radius, max(-radius, delta)),
                                      radius: radius, isExtremum: abs(abs(delta) - radius) <= roundoff)
        }
        return nil
    }

    func seededProjectedArcEnds(from values: [Double]) -> [Double]? {
        var seeded = values
        for index in topology.axisDistanceIndices {
            guard let arc = fixedArcProjection(draft.constraints[index]) else { continue }
            let start = offsets[arc.entity], absDelta = abs(arc.displacement)
            let prior = values[start + 3] + (arc.role == .end ? values[start + 4] : 0)
            let other = arc.axis == 0 ? sin(prior) : cos(prior), height = sqrt((arc.radius - absDelta) * (arc.radius + absDelta))
            var radial = Point2.zero; radial[arc.axis] = arc.displacement; radial[1 - arc.axis] = other < 0 ? -height : height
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
        for c in draft.constraints {
            guard case .scalar(let length) = c.value else { continue }
            let first: SketchRef, second: SketchRef
            switch (c.kind, c.refs.count) {
            case (.length, 1):
                guard let line = c.refs[0].entityId, let idx = positions[line], draft.entities[idx].curve.kind == .line else { continue }
                (first, second) = (line.ref(.start), line.ref(.end))
            case (.distance, 2): (first, second) = (c.refs[0], c.refs[1])
            default: continue
            }
            let otherEnds = [second] + (joints[second] ?? [])
            for candidate in [first] + (joints[first] ?? []) {
                guard let id = candidate.entityId, candidate.role.isEndpoint, otherEnds.contains(id.ref(candidate.role.oppositeEndpoint)) else { continue }
                seedDrivenArcChord(id, length: length, joints: joints, into: &values)
            }
        }
    }

    private func seedDrivenArcChord(_ id: CADID, length: Double, joints: [SketchRef: [SketchRef]], into values: inout [Double]) {
        guard !topology.lockedCurves.contains(id), let idx = positions[id],
              case .arc(let center, let priorRadius, let angle, let sweep) = draft.entities[idx].curve,
              let radius = topology.drivenRadii[id], SketchConstraint.linearDimensionRange.contains(length), length < 2 * radius else { return }
        if priorRadius == radius, abs(2 * priorRadius * sin(abs(sweep) / 2) - length) <= 8 * length.ulp { return }
        let minor = 2 * asin(length / (2 * radius)), mag = abs(sweep) > .pi ? 2 * .pi - minor : minor
        let resizedSweep = sweep < 0 ? -mag : mag, resizedAngle = angle + (sweep - resizedSweep) / 2
        let start = offsets[idx]; values[start + 3] = resizedAngle; values[start + 4] = resizedSweep
        let arc = Curve.arc(center: center, radius: radius, startAngle: resizedAngle, sweep: resizedSweep)
        for role in [SketchRef.Role.start, .end] {
            if let pt = arc.point(role) { for ep in joints[id.ref(role)] ?? [] { seedLineEndpoint(ep, at: pt, into: &values) } }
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
        values[start + 3] = first; values[start + 4] = priorSweep > 0 ? magnitude : -magnitude; return true
    }

    func seedDraggedPoint(_ drag: SketchSolver.Drag, into values: inout [Double]) -> Bool {
        let role = drag.reference.role
        guard draft.coordinateSpace.contains(drag.position), let id = drag.reference.entityId,
              !topology.lockedCurves.contains(id), let entity = positions[id] else { return false }
        let start = offsets[entity]
        switch draft.entities[entity].curve {
        case .point: guard role == .point else { return false }; writePoint(start, drag.position, into: &values)
        case .line: guard role.isEndpoint else { return false }; writePoint(start + (role == .start ? 0 : 2), drag.position, into: &values)
        case .arc:
            guard role.isEndpoint else { return false }
            let offset = drag.position - Point2(values[start], values[start + 1]) * scale
            guard offset != .zero else { return false }
            return seedArcEndpoint(role, on: entity, toward: atan2(offset.y, offset.x), into: &values)
        case .circle: return false
        case .spline: guard let offset = splineOffset(of: role) else { return false }; writePoint(start + offset, drag.position, into: &values)
        }
        return true
    }

    mutating func seededVariables() throws -> [Double] {
        var seeded = withDrivenRadii(variables)
        seedDrivenArcChords(into: &seeded)
        var seeds: [Int: Double] = [:]
        func offset(for ref: SketchRef) -> Int? {
            guard let id = ref.entityId, !topology.lockedCurves.contains(id), let idx = positions[id] else { return nil }
            switch draft.entities[idx].curve {
            case .point: return ref.role == .point ? offsets[idx] : nil
            case .line: return offsets[idx] + (ref.role == .end ? 2 : 0)
            case .arc, .circle: return offsets[idx]
            case .spline: return splineOffset(of: ref.role).map { offsets[idx] + $0 }
            }
        }
        for constraint in draft.constraints where constraint.refs.count == 2 {
            let pair: [SketchRef], distance: Double
            switch constraint.kind {
            case .distance: guard case .scalar(let length) = constraint.value else { continue }; pair = constraint.refs; distance = length
            case .tangent, .tangentInside:
                pair = constraint.refs.compactMap { ref in
                    guard let id = ref.entityId, let idx = positions[id], draft.entities[idx].curve.radius != nil else { return nil }
                    return id.ref(.center)
                }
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
                    if let (newA, newB) = knownTangentRadii(firstID, secondID) {
                        guard newA != newB else { throw SketchError.invalid("Internal tangency requires different radii.") }
                        distance = abs(newA - newB)
                        if (a < b) != (newA < newB) || distance <= SketchSolver.linearTolerance,
                           let from = draft.point(pair[0]), let to = draft.point(pair[1]), from != to {
                            let delta = distance * simd_normalize(to - from), mid = from + (to - from) * 0.5
                            let fixA = topology.centerAnchors[pair[0]], fixB = topology.centerAnchors[pair[1]]
                            writePoint(offsets[first], fixA ?? fixB.map { $0 - delta } ?? mid - delta * 0.5, into: &seeded)
                            writePoint(offsets[second], fixB ?? fixA.map { $0 + delta } ?? mid + delta * 0.5, into: &seeded)
                        }
                    } else {
                        let firstRadius = topology.tangentRadii[firstID]
                        if let fixedRadius = firstRadius ?? topology.tangentRadii[secondID],
                           let firstCenter = topology.centerAnchors[pair[0]], let secondCenter = topology.centerAnchors[pair[1]] {
                            let gap = simd_distance(firstCenter, secondCenter), outerIsFirst = a >= b
                            let signedGap = (firstRadius != nil) == outerIsFirst ? gap : -gap
                            let previous = fixedRadius - signedGap, alternate = fixedRadius + signedGap
                            let range = Curve.supportedRadiusRange, roundoff = 8 * max(fixedRadius.ulp, gap.ulp)
                            if (previous < range.lowerBound - roundoff || previous > range.upperBound + roundoff) && range.contains(alternate) {
                                alternateEnclosures[constraint.id] = !outerIsFirst
                                seeded[offsets[firstRadius == nil ? first : second] + 2] = alternate / scale
                                writePoint(offsets[first], firstCenter, into: &seeded); writePoint(offsets[second], secondCenter, into: &seeded)
                                continue
                            }
                        }
                        distance = abs(a - b)
                    }
                } else { distance = a + b }
            default: continue
            }
            guard distance > 0, distance.isFinite, let a = draft.point(pair[0]), let b = draft.point(pair[1]), simd_distance(a, b) <= 1e-10 else { continue }
            let first = offset(for: pair[0]), second = offset(for: pair[1])
            guard first != second else { continue }
            let step = max(1e-7, min(0.01, distance / scale * 0.1))
            for ep in [first, second].compactMap({ $0 }) { seeds[ep] = max(step, seeds[ep] ?? 0) }
        }
        for (ordinal, entry) in seeds.sorted(by: { $0.key < $1.key }).enumerated() {
            let angle = Double.pi / 8 + Double(ordinal) * Double.pi * (3 - sqrt(5))
            seeded[entry.key] += entry.value * cos(angle); seeded[entry.key + 1] += entry.value * sin(angle)
        }
        return seeded
    }

    // MARK: - Residual Evaluation (Full and Sparse Subset)

    func residual(_ values: [Double], drag: SketchSolver.Drag?) throws -> Residual {
        var result = Residual(); try evaluate(values, drag: drag, into: &result); return result
    }

    @inline(__always) private func point(_ e: Int, _ r: SketchRef.Role, from values: [Double]) -> Point2 {
        e == -1 ? .zero : curve(at: e, from: values).point(r)!
    }
    @inline(__always) private func line(_ e: Int, from values: [Double]) -> (Point2, Point2) {
        if case .line(let a, let b) = curve(at: e, from: values) { return (a, b) }; preconditionFailure()
    }
    @inline(__always) private func signedDistance(_ p: Point2, from a: Point2, to b: Point2) -> Double {
        let d = b - a; return SketchGeometry2D.cross(d, p - a) / max(1e-12, simd_length(d))
    }

    private func evaluateSpec(_ spec: ConstraintSpec, from values: [Double], emit: (Double, Double, Residual.Angle?) -> Void,
                              emitBound: (Double, Double, Double) -> Void, checkTangency: inout Bool) throws {
        @inline(__always) func linear(_ v: Double) { emit(v, scale, nil) }
        @inline(__always) func diff(_ d: Point2) { linear(d.x); linear(d.y) }
        @inline(__always) func angle(_ v: Double, period: Double = 2 * .pi) { emit(v.remainder(dividingBy: period), 1, .periodic(period)) }
        @inline(__always) func dir(_ e: Int) -> Double { let (a, b) = line(e, from: values); let v = b - a; return atan2(v.y, v.x) }
        func awayFromJoin(_ entity: Int, _ role: SketchRef.Role) throws -> Double {
            guard let t = curve(at: entity, from: values).tangentAwayFromEndpoint(role) else {
                throw SketchError.invalid("Tangent at Join needs a defined tangent at both endpoints.")
            }
            return atan2(t.y, t.x)
        }
        let e0 = spec.e0, e1 = spec.e1, r0 = spec.r0, r1 = spec.r1
        switch spec.kind {
        case .coincident: diff(point(e0, r0, from: values) - point(e1, r1, from: values))
        case .concentric:
            diff((e0 == -1 ? .zero : curve(at: e0, from: values).point(.center)!) - (e1 == -1 ? .zero : curve(at: e1, from: values).point(.center)!))
        case .tangent, .tangentInside:
            if spec.isCurveCurveTangency {
                let c0 = curve(at: e0, from: values), c1 = curve(at: e1, from: values)
                let a = c0.radius!, b = c1.radius!, p0 = c0.point(.center)!, p1 = c1.point(.center)!, spacing = simd_distance(p0, p1)
                if spec.kind == .tangent { linear(spacing - a - b) }
                else {
                    let known = knownTangentRadii(draft.entities[e0].id, draft.entities[e1].id)
                    let (seedA, seedB) = known ?? (draft.entities[e0].curve.radius ?? 0, draft.entities[e1].curve.radius ?? 0)
                    let gap = (alternateEnclosures[spec.id] ?? (seedA >= seedB)) ? a - b : b - a, error = spacing - gap
                    let roundoff = 8 * max(a.ulp, b.ulp, p0.x.ulp, p0.y.ulp, p1.x.ulp, p1.y.ulp)
                    let expectedGap = known.map { abs($0.0 - $0.1) } ?? gap
                    let tol = min(SketchSolver.linearTolerance, max(roundoff, min(gap, expectedGap) * 0.001))
                    checkTangency = checkTangency && gap > 0 && spacing > 0 && abs(error) <= tol && abs(gap - expectedGap) <= tol
                    linear(error)
                }
            } else {
                let straight = spec.lineTangencyLineFirst ? e0 : e1, round = spec.lineTangencyLineFirst ? e1 : e0
                let (a, b) = line(straight, from: values), rc = curve(at: round, from: values)
                let dist = signedDistance(rc.point(.center)!, from: a, to: b)
                linear((preservesLineTangencySide ? spec.lineTangencySign * dist : abs(dist)) - rc.radius!)
            }
        case .tangentAtJoin: angle(try awayFromJoin(e1, r1) - awayFromJoin(e0, r0) - .pi)
        case .horizontal: angle(dir(e0), period: .pi)
        case .vertical: angle(dir(e0) - .pi / 2, period: .pi)
        case .horizontalAlignment, .verticalAlignment:
            let axis = spec.kind == .horizontalAlignment ? 1 : 0; linear(point(e0, r0, from: values)[axis] - point(e1, r1, from: values)[axis])
        case .symmetricPoints:
            let first = point(e0, r0, from: values), second = point(e1, r1, from: values), (start, end) = line(spec.e2, from: values), d = end - start
            let tangent = d / max(1e-12, simd_length(d))
            linear(simd_dot((first - start) + (second - start), SketchGeometry2D.perp(tangent)))
            linear(simd_dot(second - first, tangent))
        case .parallel: angle(dir(e1) - dir(e0), period: .pi)
        case .perpendicular: angle(dir(e1) - dir(e0) - .pi / 2, period: .pi)
        case .equalLength: let (a0, b0) = line(e0, from: values), (a1, b1) = line(e1, from: values); linear(simd_distance(a0, b0) - simd_distance(a1, b1))
        case .equalRadius: linear(curve(at: e0, from: values).radius! - curve(at: e1, from: values).radius!)
        case .distance: linear(simd_distance(point(e0, r0, from: values), point(e1, r1, from: values)) - spec.dimension)
        case .horizontalDistance, .verticalDistance:
            let axis = spec.kind == .horizontalDistance ? 0 : 1; linear(point(e1, r1, from: values)[axis] - point(e0, r0, from: values)[axis] - spec.dimension)
        case .length: let (a, b) = line(e0, from: values); linear(simd_distance(a, b) - spec.dimension)
        case .radius: linear(curve(at: e0, from: values).radius! - spec.dimension)
        case .angle: angle(dir(e1) - dir(e0) - spec.dimension)
        case .midpoint: let (a, b) = line(e1, from: values); diff(point(e0, r0, from: values) - (a + b) * 0.5)
        case .pointOnCurve:
            let p = point(e0, r0, from: values)
            switch curve(at: e1, from: values) {
            case .line(let a, let b):
                let d = b - a, len = simd_length(d), proj = simd_dot(p - a, d) / max(1e-12, len), normal = signedDistance(p, from: a, to: b)
                linear(normal); emitBound(proj - min(len, max(0, proj)), normal, scale)
            case .circle(let c, let r): linear(simd_distance(p, c) - r)
            case .arc(let c, let r, let start, let sweep):
                let delta = p - c, dist = simd_length(delta), excess = max(0, abs((atan2(delta.y, delta.x) - (start + sweep / 2)).remainder(dividingBy: 2 * .pi)) - abs(sweep) / 2)
                let normal = dist - r; linear(normal); emitBound(2 * sqrt(max(0, dist * r)) * sin(excess / 2), normal, scale)
            case .point, .spline: preconditionFailure()
            }
        case .fixPoint: diff((r0 == .entity ? curve(at: e0, from: values).lineMidpoint! : point(e0, r0, from: values)) - spec.fixedPoint)
        case .lockCurve:
            let first = offsets[e0]
            switch draft.entities[e0].curve.kind {
            case .spline: for v in variableRange(for: e0) { linear((values[v] - variables[v]) * scale) }
            case .circle, .arc:
                for v in first..<(first + 3) { linear((values[v] - variables[v]) * scale) }
                if draft.entities[e0].curve.kind == .arc {
                    angle(values[first + 3] - variables[first + 3]); emit(values[first + 4] - variables[first + 4], 1, .signed)
                }
            case .point, .line: preconditionFailure()
            }
        }
    }

    private func dragDelta(_ drag: SketchSolver.Drag, from values: [Double]) throws -> Point2 {
        let ref = drag.reference
        if ref == .origin { return -drag.position }
        guard let id = ref.entityId, let idx = positions[id], let pt = curve(at: idx, from: values).point(ref.role) else {
            throw SketchError.invalid("Select geometry compatible with the constraint.")
        }
        return pt - drag.position
    }

    func evaluate(_ values: [Double], drag: SketchSolver.Drag?, into result: inout Residual) throws {
        if let validationError { throw validationError }
        result.reset(constraintCount: specs.count)
        for spec in specs {
            let start = result.values.count; var ok = result.internalTangencySatisfied
            try evaluateSpec(spec, from: values, emit: { result.add($0, scale: $1, angle: $2) },
                             emitBound: { result.addBound($0, normal: $1, scale: $2) }, checkTangency: &ok)
            result.internalTangencySatisfied = ok; result.constraintRows.append(start..<result.values.count)
        }
        if let drag {
            let delta = try dragDelta(drag, from: values)
            if let tol = drag.cursorTolerance {
                let s = scale * max(1, 4 * (sqrt(tol) / sqrt(SketchSolver.linearTolerance)))
                result.nearbyDrag = (delta, tol); result.add(delta.x, scale: s); result.add(delta.y, scale: s)
            } else { result.add(delta.x, scale: scale); result.add(delta.y, scale: scale) }
        }
    }

    func evaluateSubset(_ values: [Double], constraints: [Int], rowStarts: [Int], drag: SketchSolver.Drag?, dragRow: Int,
                        valuesOut: inout [Double], scalesOut: inout [Double]) throws {
        var dummy = true
        for index in constraints {
            var row = rowStarts[index]
            try evaluateSpec(specs[index], from: values, emit: { v, s, _ in valuesOut[row] = v; scalesOut[row] = s; row += 1 },
                             emitBound: { v, _, s in valuesOut[row] = v; scalesOut[row] = s; row += 1 }, checkTangency: &dummy)
        }
        if let drag {
            let delta = try dragDelta(drag, from: values)
            let s = drag.cursorTolerance.map { scale * max(1, 4 * (sqrt($0) / sqrt(SketchSolver.linearTolerance))) } ?? scale
            valuesOut[dragRow] = delta.x; scalesOut[dragRow] = s; valuesOut[dragRow + 1] = delta.y; scalesOut[dragRow + 1] = s
        }
    }

    func jacobianPattern(for residual: Residual, drag: SketchSolver.Drag?, includingLockedCurves: Bool, expired: () -> Bool) -> JacobianPattern? {
        let rows = residual.values.count, columns = variables.count
        var dependencies = Array(repeating: [Int](), count: columns), rowOwner = Array(repeating: -1, count: rows)
        func include(_ entity: Int, rows: Range<Int>) {
            guard includingLockedCurves || !isLockedByEntity[entity] else { return }
            for v in variableRange(for: entity) { dependencies[v].append(contentsOf: rows) }
        }
        for (index, (constraint, rowRange)) in zip(draft.constraints, residual.constraintRows).enumerated() {
            for r in rowRange { rowOwner[r] = index }
            for entity in Set(constraint.refs.compactMap { $0.entityId.flatMap { positions[$0] } }) { include(entity, rows: rowRange) }
        }
        if let drag, let id = drag.reference.entityId, let entity = positions[id] { include(entity, rows: (rows - 2)..<rows) }

        var rowColumns = Array(repeating: [Int](), count: rows), usedGroups = Array(repeating: Set<Int>(), count: rows)
        var groups: [[Int]] = [], groupConstraintSets: [Set<Int>] = [], groupHasDrag: [Bool] = []
        for (column, affected) in dependencies.enumerated() where !affected.isEmpty {
            if expired() { return nil }
            for r in affected { rowColumns[r].append(column) }
            let used = affected.reduce(into: Set<Int>()) { $0.formUnion(usedGroups[$1]) }
            let group = groups.indices.first { !used.contains($0) } ?? groups.count
            if group == groups.count { groups.append([]); groupConstraintSets.append([]); groupHasDrag.append(false) }
            groups[group].append(column)
            for row in affected {
                usedGroups[row].insert(group)
                if rowOwner[row] >= 0 { groupConstraintSets[group].insert(rowOwner[row]) } else { groupHasDrag[group] = true }
            }
        }
        return JacobianPattern(rows: rows, columns: columns, dependencies: dependencies, rowColumns: rowColumns,
                               groups: groups, groupConstraints: groupConstraintSets.map { $0.sorted() },
                               groupHasDrag: groupHasDrag, constraintRowStarts: residual.constraintRows.map(\.lowerBound))
    }
}

/// Thin SVD of the scaled Jacobian. Damping acts on its singular values.
@_spi(Spatial) public struct SketchFactorization {
    let rows: Int, columns: Int
    public private(set) var left: [Double] = [], right: [Double] = [], singular: [Double] = []
    public var rank: Int { singular.prefix { $0 > max(1e-8, (singular.first ?? 0) * 1e-7) }.count }

    public init?(rows: Int, columns: Int, matrix: [Double], vectors: Bool = true, expired: () -> Bool = { false }) {
        self.rows = rows; self.columns = columns
        guard rows >= 0, columns >= 0, rows <= Int32.max, columns <= Int32.max, matrix.count == rows * columns else { return nil }
        guard rows > 0, columns > 0 else { return }
        guard matrix.withUnsafeBufferPointer({ buffer in
            for i in buffer.indices where !buffer[i].isFinite { return false }
            return true
        }) else { return nil }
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
        let size = singular.count
        guard size > 0 else { return result }
        // For small systems the extra allocation and two Accelerate calls
        // cost more than the projection itself.
        if rows * columns < 256 {
            for i in singular.indices {
                var dot = 0.0
                for row in 0..<rows { dot += left[i * rows + row] * residual[row] }
                let sigma = singular[i], weight = -dot * sigma / (sigma * sigma + damping)
                for col in 0..<columns { result[col] += right[col * size + i] * weight }
            }
            return result
        }
        // LAPACK returns the thin U and Vᵀ in column-major order. Project
        // into the singular basis once, damp there, then transform back.
        var weights = Array(repeating: 0.0, count: size)
        let n = vDSP_Length(size)
        vDSP_mmulD(left, 1, residual, 1, &weights, 1, n, 1, vDSP_Length(rows))
        for i in singular.indices {
            let sigma = singular[i]
            weights[i] = -weights[i] * sigma / (sigma * sigma + damping)
        }
        vDSP_mmulD(right, 1, weights, 1, &result, 1, vDSP_Length(columns), 1, n)
        return result
    }
}

// MARK: - Sketch diagnostics and automatic dimensioning

public struct SketchDefinition: Sendable {
    public struct Handle: Sendable {
        public let reference: SketchRef
        /// Coordinates that can be driven individually. Several can share one degree of freedom.
        public let axes: [String]
    }
    public let degreesOfFreedom: Int
    public let movable: [Handle]
    public let additions: [SketchConstraint]
}

extension SketchSolver {
    /// Use the production solver's rank, branch and tolerance rules for both mobility and completion.
    /// Each probe starts at the same geometry. A rejected probe can never affect a later one.
    public func definition(_ draft: SketchDraft, inferRelations: Bool = true) throws -> SketchDefinition {
        let solved = try solve(draft)
        guard let freedom = solved.degreesOfFreedom else { throw SketchError.invalid(solved.status.rawValue) }
        if freedom == 0 { return SketchDefinition(degreesOfFreedom: 0, movable: [], additions: []) }
        let source = solved.sketch.linkedSketchCopySourceDraft.outlineSourceDraft
        guard source.entities.count <= 128, source.constraints.count <= 512 else {
            throw SketchError.invalid("Fully Define supports up to 128 source entities and 512 constraints.")
        }
        let start = now()
        var movable = [SketchDefinition.Handle](), additions = [SketchConstraint]()
        let candidates = definitionCandidates(source, inferRelations: inferRelations)
        // Include hypothetical joins in the partition so unrelated geometry never enters a probe.
        var connected = source
        connected.constraints += candidates.relations
        let original = Set(source.constraints.map(\.id))
        for component in try SketchComponent.partition(connected, drag: nil) {
            let base = SketchDraft(entities: component.indices.map { source.entities[$0] },
                                   constraints: component.constraints.filter { original.contains($0.id) },
                                   coordinateSpace: source.coordinateSpace)
            guard var remaining = try solve(base).degreesOfFreedom else { throw SketchError.invalid("Could not evaluate sketch freedom.") }
            if remaining == 0 { continue }
            let ids = Set(base.entities.map(\.id))
            let dimensions = candidates.dimensions.filter { $0.refs.last?.entityId.map(ids.contains) == true }
            func test(_ constraint: SketchConstraint, on sketch: SketchDraft) throws -> Int? {
                try Task.checkCancellation()
                guard now() &- start < 2_000_000_000 else {
                    throw SketchError.invalid("Fully Define timed out. Add some dimensions first or split the sketch.")
                }
                var trial = sketch
                trial.constraints.append(constraint)
                return try solve(trial).degreesOfFreedom
            }
            var available = [SketchConstraint]()
            for dimension in dimensions {
                guard let ref = dimension.refs.last,
                      let left = try test(dimension, on: base), left < remaining else { continue }
                available.append(dimension)
                if dimension.kind == .length { continue }
                let axis = dimension.kind == .radius ? "radius" : dimension.kind == .horizontalDistance ? "x" : "y"
                if let last = movable.last, last.reference == ref {
                    movable.removeLast()
                    movable.append(.init(reference: ref, axes: last.axes + [axis]))
                } else { movable.append(.init(reference: ref, axes: [axis])) }
            }
            var working = base
            for candidate in component.constraints.filter({ !original.contains($0.id) }) + available {
                if remaining == 0 { break }
                if candidate.kind == .tangentAtJoin, !working.constraints.contains(where: {
                    $0.kind == .coincident && Set($0.refs) == Set(candidate.refs)
                }) { continue }
                guard let left = try test(candidate, on: working), left < remaining else { continue }
                remaining = left
                working.constraints.append(candidate)
                additions.append(candidate)
            }
        }
        var final = solved.sketch
        final.constraints += additions
        let check = try solve(final)
        // Solving rescales coordinates by the component extent, so an unmoved curve can still change in its last bits.
        guard check.status == .fullyConstrained,
              zip(check.sketch.entities, solved.sketch.entities).allSatisfy({ Self.unmoved($0.curve, $1.curve) }) else {
            throw SketchError.invalid("Could not fully define this sketch without moving geometry. Add a driving dimension and try again.")
        }
        return SketchDefinition(degreesOfFreedom: freedom, movable: movable, additions: additions)
    }

    private static func unmoved(_ first: Curve, _ second: Curve) -> Bool {
        let tolerance = 1e-9
        func near(_ a: Point2, _ b: Point2) -> Bool { SketchGeometry2D.near(a, b, tolerance: tolerance) }
        switch (first, second) {
        case (.point(let a), .point(let b)): return near(a, b)
        case (.line(let a, let b), .line(let c, let d)): return near(a, c) && near(b, d)
        case (.circle(let a, let r), .circle(let b, let s)): return near(a, b) && abs(r - s) <= tolerance
        case (.arc(let a, let r, let start, let sweep), .arc(let b, let s, let otherStart, let otherSweep)):
            return near(a, b) && abs(r - s) <= tolerance && abs(start - otherStart) <= tolerance && abs(sweep - otherSweep) <= tolerance
        case (.spline(let a, let b, let c, let d), .spline(let e, let f, let g, let h)):
            return near(a, e) && near(b, f) && near(c, g) && near(d, h)
        default: return false
        }
    }

    private func definitionCandidates(_ draft: SketchDraft, inferRelations: Bool)
    -> (relations: [SketchConstraint], dimensions: [SketchConstraint]) {
        var relations = [SketchConstraint](), sizes = [SketchConstraint](), coordinates = [SketchConstraint]()
        var points = [(SketchRef, Point2, Curve)]()
        let tolerance = 1e-10
        for entity in draft.entities {
            let curve = entity.curve, whole = entity.wholeReference
            if let radius = curve.radius, SketchConstraint.linearDimensionRange.contains(radius) {
                sizes.append(.dim(.radius, whole, value: radius))
            }
            if case .line(let a, let b) = curve {
                let length = simd_distance(a, b)
                if SketchConstraint.linearDimensionRange.contains(length) { sizes.append(.dim(.length, whole, value: length)) }
                if inferRelations {
                    if abs(a.y - b.y) < tolerance { relations.append(.link(.horizontal, whole)) }
                    if abs(a.x - b.x) < tolerance { relations.append(.link(.vertical, whole)) }
                }
            }
            for role in [SketchRef.Role.point, .center, .start, .end, .control1, .control2] {
                guard let p = curve.point(role) else { continue }
                let ref = SketchRef(entity.id, role)
                if SketchConstraint.axisDistanceRange.contains(p.x) { coordinates.append(.dim(.horizontalDistance, .origin, ref, value: p.x)) }
                if SketchConstraint.axisDistanceRange.contains(p.y) { coordinates.append(.dim(.verticalDistance, .origin, ref, value: p.y)) }
                guard inferRelations else { continue }
                if role == .control1 || role == .control2 {
                    let endpoint = SketchRef(entity.id, role == .control1 ? .start : .end)
                    if let end = curve.point(endpoint.role) {
                        if abs(p.y - end.y) < tolerance { relations.append(.link(.horizontalAlignment, endpoint, ref)) }
                        if abs(p.x - end.x) < tolerance { relations.append(.link(.verticalAlignment, endpoint, ref)) }
                    }
                    continue
                }
                if let (other, _, previous) = points.first(where: {
                    $0.0.entityId != ref.entityId && ($0.0.role == .center) == (role == .center) && simd_distance($0.1, p) < tolerance
                }) {
                    relations.append(.link(role == .center ? .concentric : .coincident, other, ref))
                    if let a = previous.tangentAwayFromEndpoint(other.role), let b = curve.tangentAwayFromEndpoint(role),
                       simd_length(a + b) < tolerance {
                        relations.append(.link(.tangentAtJoin, other, ref))
                    }
                }
                points.append((ref, p, curve))
            }
        }
        return (relations, sizes + coordinates)
    }

    /// Return one deletion-minimal conflict. Never certify a timeout, malformed trial, or
    /// a subset whose single-constraint removals have not each solved successfully.
    public func conflict(in draft: SketchDraft) throws -> [SketchConstraint] {
        let started = now()
        let source = draft.linkedSketchCopySourceDraft.outlineSourceDraft
        guard Set(source.entities.map(\.id)).count == source.entities.count else { return [] }
        for component in try SketchComponent.partition(source, drag: nil) where !component.constraints.isEmpty {
            var core = SketchDraft(entities: component.indices.map { source.entities[$0] },
                                   constraints: component.constraints, coordinateSpace: source.coordinateSpace)
            func status(_ trial: SketchDraft) throws -> SketchSolution.Status {
                try Task.checkCancellation()
                if now() &- started >= 500_000_000 { return .nonconvergent }
                return try solve(trial).status
            }
            let failure = try status(core)
            if failure.accepted { continue }
            guard failure != .nonconvergent, core.constraints.count <= 96 else { return [] }
            for index in core.constraints.indices.reversed() {
                var trial = core
                trial.constraints.remove(at: index)
                if try status(trial) == failure { core = trial }
            }
            for index in core.constraints.indices {
                var trial = core
                trial.constraints.remove(at: index)
                guard try status(trial).accepted else { return [] }
            }
            return core.constraints
        }
        return []
    }
}
