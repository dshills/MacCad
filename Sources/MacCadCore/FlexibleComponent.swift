import Foundation
import MacCadSketch
import simd

/// A deformable display surface. Anchors are in authored assembly coordinates,
/// before solving joints. There is no fake solid or added mass in the part.
public struct FlexibleComponent: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Kind: String, Codable, CaseIterable, Sendable { case cable, belt, spring, membrane }

    public struct Anchor: Codable, Equatable, Sendable {
        public var body: CADID?
        public var point: Point
        /// Signed centreline radius. Negative radii wrap the back of an idler.
        public var pulleyMM: Double?
        public var xFormula, yFormula, zFormula: ParameterFormula?
        public static var coordinates: [WritableKeyPath<Self, ParameterFormula?>] { [\.xFormula, \.yFormula, \.zFormula] }

        public init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            body = try data.decodeIfPresent(CADID.self, forKey: .body)
            point = try data.decode(Point.self, forKey: .point)
            pulleyMM = try data.decodeIfPresent(Double.self, forKey: .pulleyMM)
            func formula(_ key: CodingKeys) throws -> ParameterFormula? {
                // The MCP wire format uses compact mm expressions. Documents
                // retain the full formula and the identities of its parameters.
                if let text = try? data.decode(String.self, forKey: key) {
                    return try ParameterFormula(text, unit: .mm, locale: .init(identifier: "en_US_POSIX"))
                }
                return try data.decodeIfPresent(ParameterFormula.self, forKey: key)
            }
            xFormula = try formula(.xFormula)
            yFormula = try formula(.yFormula)
            zFormula = try formula(.zFormula)
        }

        public init(body: CADID? = nil, point: Point, pulleyMM: Double? = nil) {
            self.body = body; self.point = point; self.pulleyMM = pulleyMM
        }
    }

    public var name: String
    public var kind: Kind
    public var anchors: [Anchor]
    public var axis: Point?
    public var radiusMM, widthMM, coilMM, camberMM, restMM, rateNPerMM: Double?
    public var turns: Int?

    public init(name: String, kind: Kind, anchors: [Anchor]) {
        self.name = name; self.kind = kind; self.anchors = anchors
    }

    public struct Report: Encodable, Sendable {
        public let name: String
        public let points: [Point]
        /// Minimum routed length, or spring end-to-end distance.
        public var lengthMM: Double?
        public var slackMM, extensionMM, forceN, energyJ: Double?
        public var areaMM2: Double?
        public var wrapsDegrees: [Double]?
    }

    public struct Shape: Sendable {
        public var report: Report
        /// Tangent route or coil, with a repeated endpoint for a closed belt.
        public var path = [Point]()
        /// Row-major membrane grid including boundary points.
        public var nodes = [Point]()
        public static let divisions = 12
    }

    var formulas: [ParameterFormula] {
        anchors.flatMap { anchor in Anchor.coordinates.compactMap { anchor[keyPath: $0] } }
    }

    func mappingFormulas(_ transform: (ParameterFormula) throws -> ParameterFormula) rethrows -> Self {
        var copy = self
        for i in anchors.indices {
            for key in Anchor.coordinates {
                if let formula = anchors[i][keyPath: key] {
                    copy.anchors[i][keyPath: key] = try transform(formula)
                }
            }
        }
        return copy
    }

    public func resolved(using resolution: DocumentParameterResolution, names: [CADID: String]) throws -> Self {
        var copy = self
        for i in anchors.indices {
            for (axis,key) in Anchor.coordinates.enumerated() {
                guard let formula = anchors[i][keyPath:key] else { continue }
                copy.anchors[i].point[axis] = try resolution.evaluate(formula, as: .length, namesByID: names)
            }
        }
        return copy
    }

    public var supports: Set<CADID> { Set(anchors.compactMap(\.body)) }

    public static func validate(_ items: [Self], bodies: Set<CADID>) throws {
        guard items.count <= 128, Set(items.map(\.name)).count == items.count else {
            throw SketchError.invalid("Use up to 128 flexible components with unique names.")
        }
        for item in items {
            guard item.supports.isSubset(of: bodies) else {
                throw SketchError.invalid("Reattach the supports for \(item.name) before deleting their bodies.")
            }
            try item.checkInputs()
        }
    }

    private func checkInputs() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 100,
              (2...16).contains(anchors.count), anchors.allSatisfy({ simd_length($0.point) <= 1e6 && abs($0.pulleyMM ?? 0) <= 1e5 }) else {
            throw SketchError.invalid("Give the component a name and 2–16 finite support positions in mm.")
        }
        let usePulleys = anchors.contains { ($0.pulleyMM ?? 0) != 0 }
        guard (kind == .belt || kind == .cable || !usePulleys),
              kind == .spring || (coilMM == nil && turns == nil),
              kind == .belt || widthMM == nil, kind == .membrane || camberMM == nil,
              (kind == .belt || kind == .cable || axis == nil) else {
            throw SketchError.invalid("Check the fields for the selected component type in \(name).")
        }
        if kind == .membrane {
            guard anchors.count == 4, abs(camberMM ?? 0) <= 1e5, restMM == nil, rateNPerMM == nil, radiusMM == nil else {
                throw SketchError.invalid("Define \(name) by four corners in perimeter order and optional camber in mm.")
            }
            return
        }
        guard (radiusMM ?? 1) > 0, (radiusMM ?? 1) <= 1e4, (restMM ?? 1) > 0, (restMM ?? 1) <= 1e7,
              (rateNPerMM ?? 0) >= 0, (rateNPerMM ?? 0) <= 1e9, rateNPerMM == nil || restMM != nil else {
            throw SketchError.invalid("Use a positive radius and supply a rest length with any nonnegative rate for \(name).")
        }
        if let axis, !(1e-8...1e6).contains(simd_length(axis)) { throw SketchError.invalid("Enter a nonzero pulley axis for \(name).") }
        switch kind {
        case .spring:
            guard anchors.count == 2, (1...60).contains(turns ?? 8), (coilMM ?? 6) > (radiusMM ?? 1), (coilMM ?? 6) <= 1e5 else {
                throw SketchError.invalid("Use two ends, 1–60 turns and a coil radius larger than the wire radius for \(name).")
            }
        case .cable:
            guard anchors.first?.pulleyMM ?? 0 == 0, anchors.last?.pulleyMM ?? 0 == 0 else {
                throw SketchError.invalid("Use a point at each cable end of \(name).")
            }
        case .belt:
            guard (widthMM ?? 8) > 0, (widthMM ?? 8) <= 1e5,
                  anchors.allSatisfy({ abs($0.pulleyMM ?? 0) > (radiusMM ?? 1) }) else {
                throw SketchError.invalid("For \(name), use a positive width and pulley radii larger than half the belt thickness.")
            }
        case .membrane: break
        }
    }

    public func evaluate(placements: [CADID: AssemblyRigidPose] = [:]) throws -> Shape {
        try checkInputs()
        let points = anchors.map { anchor in anchor.body.flatMap { placements[$0] }?.point(anchor.point) ?? anchor.point }
        guard points.allSatisfy({ simd_length($0) < 1e8 }) else { throw SketchError.invalid("Invalid transformed support in \(name).") }
        var shape = Shape(report: Report(name: name, points: points))
        switch kind {
        case .membrane:
            try panel(&shape, points)
            return shape
        case .spring:
            let delta = points[1] - points[0], length = simd_length(delta)
            let count = turns ?? 8
            guard length >= 2 * (radiusMM ?? 1) * Double(count) else {
                throw SketchError.invalid("\(name) is shorter than its stacked turns. Increase end spacing or reduce wire size.")
            }
            let n = delta / length, x = simd_normalize(simd_cross(n, Self.leastParallel(to: n)))
            let y = simd_cross(n, x)
            for i in 0...(count * 24) {
                let angle = Double(i) * .pi / 12
                let radial = x * cos(angle) + y * sin(angle)
                shape.path.append(points[0] + delta * (Double(i) / Double(count * 24)) + radial * (coilMM ?? 6))
            }
            shape.report.lengthMM = length
        case .belt, .cable:
            try route(&shape, points)
        }
        if let restMM, let length = shape.report.lengthMM {
            let stretch = kind == .spring ? length - restMM : max(0, length - restMM)
            shape.report.extensionMM = stretch
            if kind != .spring { shape.report.slackMM = max(0, restMM - length) }
            if let rateNPerMM {
                shape.report.forceN = rateNPerMM * stretch
                shape.report.energyJ = 0.0005 * rateNPerMM * stretch * stretch
            }
        }
        return shape
    }

    public static func leastParallel(to direction: Point) -> Point {
        let v = simd_abs(direction)
        if v.x <= min(v.y, v.z) { return [1,0,0] }
        return v.y <= v.z ? [0,1,0] : [0,0,1]
    }

    /// Shared validity and signed displacement for CPU and GPU tessellation.
    public func membraneLift(corners p: [Point]) throws -> Point {
        guard p.count == 4 else { throw SketchError.invalid("A membrane requires four corners.") }
        let a = p[1] - p[0], b = p[2] - p[3], c = p[3] - p[0], d = p[2] - p[1]
        let normal = simd_cross(a + b, c + d)
        guard simd_length(normal) > 1e-8,
              [simd_cross(a,c), simd_cross(a,d), simd_cross(b,c), simd_cross(b,d)].allSatisfy({ simd_dot(normal, $0) > 0 }) else {
            throw SketchError.invalid("Keep the four corners of \(name) distinct and in perimeter order, without folds.")
        }
        return simd_normalize(normal) * (camberMM ?? 0)
    }

    private func panel(_ shape: inout Shape, _ p: [Point]) throws {
        let count = Shape.divisions, pitch = count + 1
        let a = p[1] - p[0], b = p[2] - p[3], c = p[3] - p[0]
        let lift = try membraneLift(corners: p)
        var area = 0.0
        for row in 0...count {
            let v = Double(row) / Double(count)
            let start = p[0] + c * v, span = a * (1 - v) + b * v
            for col in 0...count {
                let u = Double(col) / Double(count)
                let point = start + span * u + lift * (16 * u * v * (1 - u) * (1 - v))
                let i = shape.nodes.count
                if row > 0, col > 0 {
                    let left = shape.nodes[i-1], top = shape.nodes[i-pitch], origin = shape.nodes[i-pitch-1]
                    area += 0.5 * simd_length(simd_cross(left - point, top - point))
                    area += 0.5 * simd_length(simd_cross(left - origin, top - origin))
                }
                shape.nodes.append(point)
            }
        }
        shape.report.areaMM2 = area
    }

    private func route(_ shape: inout Shape, _ p: [Point]) throws {
        let radii = anchors.map { $0.pulleyMM ?? 0 }
        let n = simd_normalize(axis ?? [0,0,1])
        let count = p.count, closed = kind == .belt
        if radii.contains(where: { $0 != 0 }) {
            for i in 1..<count {
                guard abs(simd_dot(p[i] - p[0], n)) < 1e-6 else {
                    throw SketchError.invalid("Keep the pulley centers of \(name) in a plane perpendicular to the axis.")
                }
            }
        }
        // Contact points share a common signed normal on each tangent span.
        var enter = p, exit = p
        let spans = closed ? count : count - 1
        var straight = 0.0
        for i in 0..<spans {
            let j = (i + 1) % count, delta = p[j] - p[i], length = simd_length(delta)
            guard length > abs(radii[i]) + abs(radii[j]) + 1e-6 else {
                throw SketchError.invalid("Separate supports \(i+1) and \(j+1) on \(name). Their pitch circles overlap or touch.")
            }
            if radii[i] != 0 || radii[j] != 0 {
                let unit = delta / length, cosine = (radii[i] - radii[j]) / length
                let radial = unit * cosine + simd_cross(unit, n) * sqrt(1 - cosine * cosine)
                exit[i] += radial * radii[i]
                enter[j] += radial * radii[j]
            }
            straight += simd_distance(exit[i], enter[j])
        }
        var length = straight
        var wraps = [Double](repeating: 0, count: count)
        for i in 0..<count where radii[i] != 0 {
            let a = enter[i] - p[i], b = exit[i] - p[i]
            var angle = atan2(simd_dot(simd_cross(a,b), n), simd_dot(a,b))
            if angle * radii[i] < -1e-10 { angle += radii[i] > 0 ? 2 * .pi : -2 * .pi }
            wraps[i] = angle
            length += abs(angle * radii[i])
        }
        shape.report.lengthMM = length
        shape.report.wrapsDegrees = wraps.map { $0 * 180 / .pi }
        // Share excess length in proportion to the free tangent spans. Invert
        // the sampled parabola length once so the displayed slack is conserved.
        let excess = max(0, (restMM ?? length) - length)
        let sag = excess > 0 ? Self.sagRatio(for: 1 + excess / straight) : 0
        shape.path.append(exit[0])
        for i in 0..<spans {
            let j = (i + 1) % count
            if sag > 0 {
                let delta = enter[j] - exit[i], side = simd_normalize(delta)
                let down: Point = [0,0,-1]
                let normal = closed ? simd_cross(side, n) : down - side * simd_dot(side, down)
                let direction = simd_length(normal) > 1e-6 ? simd_normalize(normal) : Self.leastParallel(to: side)
                let bow = direction * (sag * simd_length(delta))
                for k in 1..<24 {
                    let t = Double(k) / 24
                    shape.path.append(exit[i] + delta * t + bow * (4 * t * (1-t)))
                }
            }
            shape.path.append(enter[j])
            if abs(wraps[j]) > 1e-10 {
                let segments = Int(ceil(abs(wraps[j]) * 32 / .pi))
                for k in 1..<segments {
                    let angle = wraps[j] * Double(k) / Double(segments)
                    shape.path.append(p[j] + simd_quatd(angle: angle, axis: n).act(enter[j] - p[j]))
                }
                shape.path.append(exit[j])
            }
        }
    }

    private static func sagRatio(for length: Double) -> Double {
        var low = 0.0, high = length
        for _ in 0..<36 {
            let middle = (low + high) / 2
            var sum = 0.0
            for i in 1...24 {
                let slope = 4 * middle * (1 - Double(2*i-1) / 24)
                sum += sqrt(1 + slope * slope) / 24
            }
            if sum < length { low = middle } else { high = middle }
        }
        return (low + high) / 2
    }
}
