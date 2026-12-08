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
}

public struct SketchSolver: Sendable {
    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    public static let linearTolerance = 0.00001
    public static let angularTolerance = 0.000001

    public struct Drag: Sendable {
        public let reference: SketchRef
        public let position: Point2
        public init(_ reference: SketchRef, to position: Point2) {
            self.reference = reference
            self.position = position
        }
    }

    private let now: @Sendable () -> UInt64
    public init(now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.now = now
    }

    public func solve(_ draft: SketchDraft, drag: Drag? = nil) throws -> SketchSolution {
        let span = Self.performance.beginInterval("Sketch solve", id: Self.performance.makeSignpostID())
        defer { Self.performance.endInterval("Sketch solve", span) }
        guard draft.entities.allSatisfy({ $0.curve.isValid }),
              Set(draft.entities.map(\.id)).count == draft.entities.count,
              Set(draft.constraints.map(\.id)).count == draft.constraints.count else {
            throw SketchError.invalid("Invalid or duplicate sketch geometry.")
        }
        let system = Equations(draft)
        var values = system.seededVariables()
        let started = now()
        let expired = { self.now() &- started >= 1_000_000_000 || Task.isCancelled }
        var residual = try system.residual(values, drag: drag)
        var damping = 1e-5
        for _ in 0..<60 {
            if expired() { return solution(.nonconvergent, draft, residual) }
            if residual.accepted {
                let hard = try system.residual(values, drag: nil)
                let decomposition = try factor(system, values, hard, drag: nil, forRank: true, expired: expired)
                if expired() { return solution(.nonconvergent, draft, hard) }
                guard let decomposition else { return solution(.nonconvergent, draft, hard) }
                let sketch = system.unpack(values)
                guard sketch.entities.allSatisfy({ $0.curve.isValid }) else {
                    return solution(.inconsistent, draft, residual)
                }
                if decomposition.rank < hard.values.count { return solution(.redundant, draft, hard) }
                return solution(decomposition.rank == values.count ? .fullyConstrained : .underconstrained, sketch, hard)
            }
            guard let decomposition = try factor(system, values, residual, drag: drag, expired: expired) else {
                return solution(.nonconvergent, draft, residual)
            }
            let step = decomposition.step(residual.scaled, damping: damping)
            let candidate = zip(values, step).map(+)
            guard candidate.allSatisfy(\.isFinite) else { return solution(.nonconvergent, draft, residual) }
            if let trial = try? system.residual(candidate, drag: drag), trial.norm < residual.norm {
                values = candidate
                residual = trial
                damping = max(1e-12, damping * 0.3)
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

    private func solution(_ status: SketchSolution.Status, _ draft: SketchDraft, _ residual: Residual) -> SketchSolution {
        SketchSolution(status: status, sketch: draft, linearResidual: residual.linear, angularResidual: residual.angular)
    }

    private func factor(_ system: Equations, _ values: [Double], _ residual: Residual,
                        drag: Drag?, forRank: Bool = false, expired: () -> Bool) throws -> Factorization? {
        let rows = residual.values.count
        guard rows > 0, !values.isEmpty else { return Factorization(rows: rows, columns: values.count, matrix: []) }
        var matrix: [Double] = []
        for index in values.indices {
            if expired() { return nil }
            let epsilon = max(system.steps[index], 32 * Double.ulpOfOne * max(1, abs(values[index])))
            var plus = values, minus = values
            plus[index] += epsilon
            minus[index] -= epsilon
            let upper = try system.residual(plus, drag: drag).scaled
            let lower = try system.residual(minus, drag: drag).scaled
            matrix += upper.indices.map { row in
                let difference = upper[row] - lower[row]
                let delta = residual.periods[row].map { difference.remainder(dividingBy: $0) } ?? difference
                return delta / (2 * epsilon)
            }
        }
        if forRank {
            // Normalize sensitivity for rank classification only. The optimization
            // step still uses the original Jacobian and its matching residual weights.
            for row in 0..<rows {
                let maximum = values.indices.reduce(0.0) { max($0, abs(matrix[$1 * rows + row])) }
                if maximum > 1e-12 {
                    for column in values.indices { matrix[column * rows + row] /= maximum }
                }
            }
            for column in values.indices {
                let range = (column * rows)..<((column + 1) * rows)
                let maximum = matrix[range].map(abs).max() ?? 0
                if maximum > 1e-12 {
                    for index in range { matrix[index] /= maximum }
                }
            }
        }
        return Factorization(rows: rows, columns: values.count, matrix: matrix)
    }
}

private struct Residual {
    var values: [Double] = []
    var scales: [Double] = []
    var periods: [Double?] = []
    var scaled: [Double] { zip(values, scales).map(/) }
    var norm: Double { scaled.reduce(0) { $0 + $1 * $1 } }
    var linear: Double { maximum(angle: false) }
    var angular: Double { maximum(angle: true) }
    var accepted: Bool { linear <= SketchSolver.linearTolerance && angular <= SketchSolver.angularTolerance }

    mutating func add(_ value: Double, scale: Double, period: Double? = nil) {
        values.append(value)
        scales.append(scale)
        periods.append(period)
    }

    private func maximum(angle: Bool) -> Double {
        zip(values, periods).lazy.filter { ($0.1 != nil) == angle }.map { abs($0.0) }.max() ?? 0
    }
}

private struct Equations {
    let draft: SketchDraft
    let scale: Double
    let variables: [Double]
    let steps: [Double]
    let positions: [CADID: Int]
    let offsets: [Int]

    init(_ draft: SketchDraft) {
        self.draft = draft
        let coordinates = draft.entities.flatMap { $0.curve.points }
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
                steps += Array(repeating: min(1e-7, r / scale * 1e-4), count: 3) + [1e-7, 1e-7]
            }
        }
        variables = data
        self.steps = steps
        self.positions = positions
        self.offsets = offsets
    }

    /// A positive distance has no central-difference gradient at coincident endpoints.
    /// Start those pairs a small distance apart and let all constraints converge together.
    func seededVariables() -> [Double] {
        var seeded = variables
        var seeds: [Int: Double] = [:]
        func offset(for ref: SketchRef) -> Int? {
            guard let id = ref.entityId, let index = positions[id] else { return nil }
            switch draft.entities[index].curve {
            case .line: return offsets[index] + (ref.role == .end ? 2 : 0)
            case .arc, .circle: return offsets[index]
            }
        }
        for constraint in draft.constraints where constraint.kind == .distance {
            guard constraint.refs.count == 2, case .scalar(let distance) = constraint.value,
                  distance > 0, distance.isFinite,
                  let a = draft.point(constraint.refs[0]), let b = draft.point(constraint.refs[1]),
                  simd_distance(a, b) <= 1e-10 else { continue }
            let first = offset(for: constraint.refs[0]), second = offset(for: constraint.refs[1])
            guard first != second else { continue }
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
        var index = 0
        var result = draft
        for position in result.entities.indices {
            let p = Point2(values[index], values[index + 1]) * scale
            switch result.entities[position].curve {
            case .line:
                let end = Point2(values[index + 2], values[index + 3]) * scale
                result.entities[position].curve = .line(p, end)
                index += 4
            case .circle:
                result.entities[position].curve = .circle(center: p, radius: values[index + 2] * scale)
                index += 3
            case .arc:
                result.entities[position].curve = .arc(center: p, radius: values[index + 2] * scale,
                                                       startAngle: values[index + 3], sweep: values[index + 4])
                index += 5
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
        func linear(_ value: Double) { result.add(value, scale: scale) }
        func difference(_ delta: Point2) { linear(delta.x); linear(delta.y) }
        func angle(_ value: Double, period: Double = 2 * .pi) {
            result.add(value.remainder(dividingBy: period), scale: 1, period: period)
        }
        func direction(_ ref: SketchRef) throws -> Double {
            let value = try vector(ref)
            return atan2(value.y, value.x)
        }
        for constraint in draft.constraints {
            let kind = constraint.kind, refs = constraint.refs
            let unary: [SketchConstraint.Kind] = [.horizontal, .vertical, .length, .radius, .fixPoint]
            guard refs.count == (unary.contains(kind) ? 1 : 2) else { throw invalid() }
            var dimension = 0.0
            if kind.hasScalar {
                guard case .scalar(let value) = constraint.value, value.isFinite else {
                    throw SketchError.invalid("Enter a finite driving dimension.")
                }
                if kind == .angle {
                    guard value > 0, value < 2 * .pi else {
                        throw SketchError.invalid("Enter an angle greater than 0° and less than 360°.")
                    }
                } else {
                    guard (0.001...200_000).contains(value) else {
                        throw SketchError.invalid("Enter a driving length of at least 0.001 mm and at most 200,000 mm.")
                    }
                }
                dimension = value
            } else if kind != .fixPoint && constraint.value != nil { throw invalid() }
            switch kind {
            case .coincident: difference(try point(refs[0]) - point(refs[1]))
            case .horizontal: angle(try direction(refs[0]), period: .pi)
            case .vertical: angle(try direction(refs[0]) - .pi / 2, period: .pi)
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
                      abs(position.x) <= 100_000, abs(position.y) <= 100_000 else { throw invalid() }
                difference(try point(refs[0]) - position)
            }
        }
        if let drag { difference(try point(drag.reference) - drag.position) }
        return result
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

    init?(rows: Int, columns: Int, matrix: [Double]) {
        self.rows = rows; self.columns = columns
        guard rows > 0, columns > 0 else { return }
        guard rows <= Int32.max, columns <= Int32.max, matrix.allSatisfy(\.isFinite) else { return nil }
        let size = min(rows, columns)
        var m = Int32(rows), n = Int32(columns)
        var lda = m, ldu = m, ldvt = Int32(size)
        var jobLeft = Int8(83), jobRight = Int8(83) // 'S'
        var matrix = matrix
        singular = Array(repeating: 0, count: size)
        left = Array(repeating: 0, count: rows * size)
        right = Array(repeating: 0, count: columns * size)
        var workCount: Int32 = -1, info: Int32 = 0
        var query = 0.0
        dgesvd_(&jobLeft, &jobRight, &m, &n, &matrix, &lda, &singular, &left, &ldu, &right, &ldvt,
                &query, &workCount, &info)
        guard info == 0, query >= 1, query <= Double(Int32.max) else { return nil }
        workCount = Int32(query.rounded(.up))
        var work = Array(repeating: 0.0, count: Int(workCount))
        dgesvd_(&jobLeft, &jobRight, &m, &n, &matrix, &lda, &singular, &left, &ldu, &right, &ldvt,
                &work, &workCount, &info)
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
