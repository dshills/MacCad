import CoreGraphics
import MacCadSketch
import simd

enum SketchLineAxis: Equatable {
    case horizontal, vertical

    var title: String { self == .horizontal ? "Horizontal" : "Vertical" }
    var constraint: SketchConstraint.Kind { self == .horizontal ? .horizontal : .vertical }

    func aligning(_ point: Point2, to start: Point2) -> Point2 {
        self == .horizontal ? Point2(point.x, start.y) : Point2(start.x, point.y)
    }
}

enum SketchDrawingTarget: Equatable {
    case point(SketchRef), midpoint(CADID), intersection, tangent, alignment(SketchLineAxis), grid

    var attachment: SketchSnap? {
        switch self {
        case .point(let reference): .point(reference)
        case .midpoint(let id): .midpoint(id)
        default: nil
        }
    }

    fileprivate func precedes(_ other: Self) -> Bool {
        func rank(_ target: Self) -> Int {
            switch target {
            case .point: 0; case .midpoint: 1; case .intersection: 2; case .tangent: 3; case .alignment: 4; case .grid: 5
            }
        }
        if case .midpoint(let first) = self, case .midpoint(let second) = other { return first < second }
        return rank(self) < rank(other)
    }
}

struct SketchDrawingInference: Equatable {
    let point: Point2
    var target: SketchDrawingTarget? = nil
    var skippedDenseCurves = false
}

extension Paper {
    var gridInterval: Double { pow(10, ceil(log10(12 / scale))) }

    func inferDrawingSnap(at cursor: CGPoint, handles: [(SketchRef, Point2)], entities: [SketchEntity],
                          lineStart: Point2? = nil, gridStep: Double? = nil, bypassing: Bool = false) -> SketchDrawingInference {
        let position = world(cursor)
        let visible = CGRect(origin: .zero, size: size)
        guard !bypassing, visible.contains(cursor) else { return .init(point: position) }

        let points = pointHits(handles, at: cursor, preferOrigin: true)
        if let point = points.first(where: { $0.0.role != .center }) {
            return .init(point: point.1, target: .point(point.0))
        }

        var best: SketchDrawingInference?, bestDistance = CGFloat.infinity
        func consider(_ point: Point2, _ target: SketchDrawingTarget) {
            let screenPoint = screen(point)
            let distance = hypot(cursor.x - screenPoint.x, cursor.y - screenPoint.y)
            let preferredTie = distance == bestDistance && best?.target.map { target.precedes($0) } == true
            guard visible.contains(screenPoint), distance <= Self.pointHitRadius, distance < bestDistance || preferredTie else { return }
            best = .init(point: point, target: target); bestDistance = distance
        }
        if let center = points.first { consider(center.1, .point(center.0)) }

        let maximumNearbyCurves = 64
        let worldRadius = Self.pointHitRadius / scale
        var nearby: [SketchEntity] = []
        for entity in entities {
            if let midpoint = entity.curve.lineMidpoint { consider(midpoint, .midpoint(entity.id)) }
            if nearby.count <= maximumNearbyCurves, entity.curve.supportsAnalyticSnap,
               entity.curve.distance(to: position, splineDeviation: 0.25 / scale) <= worldRadius {
                nearby.append(entity)
            }
        }
        let dense = nearby.count > maximumNearbyCurves
        if !dense {
            nearby.sort { $0.id < $1.id }
            for (index, entity) in nearby.enumerated() {
                for other in nearby[(index + 1)...] {
                    for point in entity.curve.finiteSnapIntersections(with: other.curve) { consider(point, .intersection) }
                }
                if let lineStart {
                    for point in entity.curve.externalTangentSnapPoints(from: lineStart) { consider(point, .tangent) }
                }
            }
        }
        if best == nil, let lineStart {
            consider(SketchLineAxis.horizontal.aligning(position, to: lineStart), .alignment(.horizontal))
            consider(SketchLineAxis.vertical.aligning(position, to: lineStart), .alignment(.vertical))
        }
        if best == nil, let gridStep, gridStep.isFinite, gridStep > 0 {
            let rounded = Point2((position.x / gridStep).rounded(), (position.y / gridStep).rounded()) * gridStep
            if visible.contains(screen(rounded)) { best = .init(point: rounded, target: .grid) }
        }
        var result = best ?? .init(point: position)
        result.skippedDenseCurves = dense
        return result
    }
}
