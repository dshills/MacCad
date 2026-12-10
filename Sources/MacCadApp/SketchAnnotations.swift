import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct SketchDimensionMark: Identifiable {
    let id: CADID
    let kind: SketchConstraint.Kind
    let label: String
    let labelPosition: CGPoint
    let path: Path
    var angular: Bool { kind == .angle }
    var fixedPoint: Bool { kind == .fixPoint }
    var labelSize: CGSize { Self.labelSize(for: kind, label: label) }
    var labelFrame: CGRect { Self.frame(at: labelPosition, size: labelSize) }

    static let relationMarkSize = CGSize(width: 20, height: 18)

    private typealias DimensionProjection = (path: Path, label: CGVector, leader: CGVector)

    static func layout(for sketch: SketchDraft, in plane: Paper, unit: LengthUnit, active: CADID?,
                       avoiding overlays: [CGRect] = []) -> [Self] {
        var ordered = sketch.constraints.filter { $0.kind.hasScalar }
        ordered += sketch.constraints.filter { !$0.kind.hasScalar }
        let exclusions = overlays.filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
        let marks = layout(ordered, in: plane, sketch: sketch, unit: unit, active: active, avoiding: exclusions)
        // A visible mark must stay under the pointer when it gains emphasis.
        guard let active, !marks.contains(where: { $0.id == active }),
              let index = ordered.firstIndex(where: { $0.id == active }), index > 0 else { return marks }
        ordered.insert(ordered.remove(at: index), at: 0)
        return layout(ordered, in: plane, sketch: sketch, unit: unit, active: active, avoiding: exclusions)
    }

    private static func layout(_ ordered: [SketchConstraint], in plane: Paper,
                               sketch: SketchDraft, unit: LengthUnit, active: CADID?, avoiding exclusions: [CGRect]) -> [Self] {
        let curves = Dictionary(uniqueKeysWithValues: sketch.entities.map { ($0.id, $0.curve) })
        let viewport = CGRect(origin: .zero, size: plane.size)
        let visibleHandles = ([plane.screen(.zero)] + sketch.entities.flatMap { entity in
            entity.pointHandles.map { plane.screen($0.position) }
        }).filter(viewport.contains)
        var occupied: [CGRect] = [], marks: [Self] = []
        var deferred: [(constraint: SketchConstraint, label: String, position: CGPoint, path: Path, leader: CGVector?)] = []
        let workArea = CGRect(x: 4, y: 29, width: max(0, plane.size.width - 8), height: max(0, plane.size.height - 80))

        func canPlace(_ frame: CGRect) -> Bool {
            let clearance = Paper.pointHitRadius
            return workArea.contains(frame) && !occupied.contains(where: { $0.intersects(frame) })
                && !exclusions.contains(where: { $0.intersects(frame) })
                && !visibleHandles.contains(where: frame.insetBy(dx: -clearance, dy: -clearance).contains)
        }
        func place(_ constraint: SketchConstraint, label: String, at position: CGPoint, path: Path) {
            let mark = Self(id: constraint.id, kind: constraint.kind, label: label, labelPosition: position, path: path)
            occupied.append(mark.labelFrame); marks.append(mark)
        }

        for constraint in ordered {
            func curve(_ index: Int) -> Curve? {
                constraint.refs.indices.contains(index) ? constraint.refs[index].entityId.flatMap { curves[$0] } : nil
            }
            func anchor(_ ref: SketchRef) -> Point2? {
                if ref == .origin { return .zero }
                guard let curve = ref.entityId.flatMap({ curves[$0] }) else { return nil }
                if let position = curve.point(ref.role) { return position }
                if case .line(let a, let b) = curve { return (a + b) / 2 }
                return curve.point(.center)
            }
            guard case .scalar(let amount) = constraint.value else {
                if let glyph = relationMarkLabel(constraint.kind), let ref = constraint.refs.first,
                   let location = relationLocation(constraint.kind, refs: constraint.refs, anchor: anchor)
                       ?? tangentContact(constraint.kind, curve(0), curve(1)) ?? anchor(ref) {
                    let base = vector(plane.screen(location)), fixed = constraint.kind == .fixPoint
                    let offsets: [CGVector] = fixed
                        ? [.init(dx: 21, dy: -15), .init(dx: -21, dy: -15), .init(dx: 21, dy: 15), .init(dx: -21, dy: 15)]
                        : [.init(dx: 13, dy: -12), .init(dx: -13, dy: -12), .init(dx: 13, dy: 13)]
                    let witness: Path
                    if constraint.kind == .symmetricPoints, active == constraint.id, constraint.refs.count == 3,
                       let first = anchor(constraint.refs[0]), let second = anchor(constraint.refs[1]) {
                        witness = stroke([[vector(plane.screen(first)), vector(plane.screen(second))]])
                    } else { witness = Path() }
                    let positions = offsets.map { base + $0 }, size = labelSize(for: constraint.kind, label: glyph)
                    if let position = positions.first(where: { canPlace(frame(at: point($0), size: size)) }) {
                        place(constraint, label: glyph, at: point(position), path: fixed ? stroke([[base, position]]) : witness)
                    } else if let preferred = positions.first {
                        deferred.append((constraint, glyph, point(preferred), witness, fixed ? base : nil))
                    }
                }
                continue
            }
            let projection: DimensionProjection?, label: String
            switch constraint.kind {
            case .length:
                guard case .line(let a, let b) = curve(0) else { continue }
                projection = linear(a, b, in: plane); label = "\(Dimensions.format(amount, unit: unit)) \(unit.rawValue)"
            case .distance:
                guard constraint.refs.count == 2, let a = anchor(constraint.refs[0]), let b = anchor(constraint.refs[1]) else { continue }
                projection = linear(a, b, in: plane); label = "\(Dimensions.format(amount, unit: unit)) \(unit.rawValue)"
            case .horizontalDistance, .verticalDistance:
                guard constraint.refs.count == 2, let a = anchor(constraint.refs[0]), let b = anchor(constraint.refs[1]) else { continue }
                let horizontal = constraint.kind == .horizontalDistance
                projection = axisDistance(a, b, horizontal: horizontal, in: plane)
                label = "\(horizontal ? "X" : "Y") \(Dimensions.format(amount, unit: unit)) \(unit.rawValue)"
            case .radius:
                guard let curve = curve(0), let center = curve.point(.center), let radius = curve.radius else { continue }
                let direction = if case .arc(_, _, let start, let sweep) = curve { start + sweep / 2 } else { Double.pi / 5 }
                let outward = CGVector(dx: cos(direction), dy: -sin(direction))
                let inner = vector(plane.screen(center)), outer = inner + outward * (radius * plane.scale), tip = outer + outward * 28
                projection = (stroke([[inner, tip], tick(at: outer, tangent: outward)]), tip + outward * 18, tip)
                label = "R\(Dimensions.format(amount, unit: unit)) \(unit.rawValue)"
            case .angle:
                guard case .line(let a, let b) = curve(0), case .line(let c, let d) = curve(1) else { continue }
                projection = angle(from: b - a, to: d - c, at: a, sweep: amount, in: plane)
                label = "\(ModelCommand.angleText(amount))°"
            default: continue
            }
            guard let projection else { continue }
            let position = point(projection.label)
            if canPlace(frame(at: position, size: labelSize(for: constraint.kind, label: label))) {
                place(constraint, label: label, at: position, path: projection.path)
            } else {
                deferred.append((constraint, label, position, projection.path, projection.leader))
            }
        }

        // Try alternate positions only after reserving the marks that already fit.
        for mark in deferred {
            let size = labelSize(for: mark.constraint.kind, label: mark.label)
            guard let position = nearbyPosition(from: mark.position, size: size, within: workArea,
                                                avoiding: exclusions, canPlace: canPlace) else { continue }
            var path = mark.path
            if let leader = mark.leader { path.addLines([point(leader), position]) }
            place(mark.constraint, label: mark.label, at: position, path: path)
        }
        return marks
    }

    private static func labelSize(for kind: SketchConstraint.Kind, label: String) -> CGSize {
        let width = 8 * CGFloat(label.count) + 10
        if kind.hasScalar { return CGSize(width: width, height: 22) }
        if kind == .fixPoint { return relationMarkSize }
        return CGSize(width: max(relationMarkSize.width, width), height: relationMarkSize.height)
    }

    private static func frame(at position: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: position.x - size.width / 2, y: position.y - size.height / 2, width: size.width, height: size.height)
    }

    private static func nearbyPosition(from preferred: CGPoint, size: CGSize, within area: CGRect,
                                       avoiding exclusions: [CGRect], canPlace: (CGRect) -> Bool) -> CGPoint? {
        guard area.width >= size.width, area.height >= size.height else { return nil }
        let centers = area.insetBy(dx: size.width / 2, dy: size.height / 2)
        let clearance = Paper.pointHitRadius + 2
        let xStep = size.width / 2 + clearance, yStep = size.height / 2 + clearance
        guard centers.insetBy(dx: -max(48, xStep), dy: -max(48, yStep)).contains(preferred) else { return nil }
        var offsets: [CGVector] = [.zero, .init(dx: 0, dy: -yStep), .init(dx: 0, dy: yStep),
                                   .init(dx: xStep, dy: 0), .init(dx: -xStep, dy: 0),
                                   .init(dx: xStep, dy: -yStep), .init(dx: -xStep, dy: -yStep),
                                   .init(dx: xStep, dy: yStep), .init(dx: -xStep, dy: yStep)]
        let preferredFrame = frame(at: preferred, size: size)
        for overlay in exclusions where overlay.intersects(preferredFrame) {
            // A wrapped tool strip may take up more than one normal placement step.
            offsets.append(contentsOf: [
                .init(dx: overlay.minX - preferredFrame.maxX - 1, dy: 0),
                .init(dx: overlay.maxX - preferredFrame.minX + 1, dy: 0),
                .init(dx: 0, dy: overlay.minY - preferredFrame.maxY - 1),
                .init(dx: 0, dy: overlay.maxY - preferredFrame.minY + 1)
            ])
        }
        return offsets.map {
            CGPoint(x: min(centers.maxX, max(centers.minX, preferred.x + $0.dx)),
                    y: min(centers.maxY, max(centers.minY, preferred.y + $0.dy)))
        }.filter { canPlace(frame(at: $0, size: size)) }.min {
            hypot($0.x - preferred.x, $0.y - preferred.y) < hypot($1.x - preferred.x, $1.y - preferred.y)
        }
    }

    private static func relationMarkLabel(_ kind: SketchConstraint.Kind) -> String? {
        switch kind {
        case .coincident: "◌"
        case .horizontal, .horizontalAlignment: "H"
        case .vertical, .verticalAlignment: "V"
        case .parallel: "∥"
        case .perpendicular: "⊥"
        case .equalLength, .equalRadius: "="
        case .midpoint: "M"
        case .pointOnCurve: "∈"
        case .symmetricPoints: "↔"
        case .concentric: "◎"
        case .tangent, .tangentAtJoin: "T"
        case .tangentInside: "Ti"
        case .fixPoint: kind.title
        case .distance, .horizontalDistance, .verticalDistance, .length, .radius, .angle, .lockCurve: nil
        }
    }

    private static func relationLocation(_ kind: SketchConstraint.Kind, refs: [SketchRef],
                                         anchor: (SketchRef) -> Point2?) -> Point2? {
        guard kind == .horizontalAlignment || kind == .verticalAlignment || kind == .symmetricPoints,
              refs.count >= 2,
              let first = anchor(refs[0]), let second = anchor(refs[1]) else { return nil }
        return (first + second) * 0.5
    }

    private static func tangentContact(_ kind: SketchConstraint.Kind, _ first: Curve?, _ second: Curve?) -> Point2? {
        guard kind == .tangent || kind == .tangentInside, let first, let second else { return nil }
        if let a = first.point(.center), let b = second.point(.center), let radius = first.radius {
            let separation = b - a
            guard simd_length(separation) > SketchSolver.linearTolerance else { return nil }
            let outward = kind == .tangentInside && radius < (second.radius ?? 0) ? -1.0 : 1.0
            return a + outward * radius * simd_normalize(separation)
        }
        let straight = first.kind == .line ? first : second, circular = first.kind == .line ? second : first
        guard case .line(let a, let b) = straight, let center = circular.point(.center) else { return nil }
        let direction = simd_normalize(b - a)
        return a + simd_dot(center - a, direction) * direction
    }

    private static func linear(_ a: Point2, _ b: Point2, in plane: Paper) -> DimensionProjection? {
        let start = vector(plane.screen(a)), end = vector(plane.screen(b)), delta = end - start
        let length = hypot(delta.dx, delta.dy)
        guard length >= 4 else { return nil }
        let tangent = delta * (1 / length)
        var normal = CGVector(dx: -tangent.dy, dy: tangent.dx)
        let midpoint = (start + end) * 0.5
        let relative = midpoint - CGVector(dx: plane.size.width / 2, dy: plane.size.height / 2)
        if relative.dx * normal.dx + relative.dy * normal.dy < 0 { normal = normal * -1 }
        let left = start + normal * 24, right = end + normal * 24
        let path = stroke([[start + normal * 3, left + normal * 5], [end + normal * 3, right + normal * 5],
                           [left, right], tick(at: left, tangent: tangent), tick(at: right, tangent: tangent)])
        return (path, midpoint + normal * 35, midpoint + normal * 24)
    }

    private static func axisDistance(_ a: Point2, _ b: Point2, horizontal: Bool, in plane: Paper) -> DimensionProjection {
        let start = vector(plane.screen(a)), end = vector(plane.screen(b))
        let tangent = horizontal ? CGVector(dx: 1, dy: 0) : CGVector(dx: 0, dy: 1)
        let outward = horizontal ? CGVector(dx: 0, dy: 1) : CGVector(dx: 1, dy: 0)
        let first = horizontal ? start.dy : start.dx, second = horizontal ? end.dy : end.dx
        let center = (horizontal ? plane.size.height : plane.size.width) / 2
        let direction: CGFloat = (first + second) / 2 >= center ? 1 : -1
        let normal = outward * direction
        let rail = (direction > 0 ? max(first, second) : min(first, second)) + 24 * direction
        let left = start + outward * (rail - first), right = end + outward * (rail - second)
        let middle = (left + right) * 0.5
        var segments = [[start + normal * 3, left + normal * 5], [end + normal * 3, right + normal * 5],
                        [left, right], tick(at: left, tangent: tangent)]
        if hypot(left.dx - right.dx, left.dy - right.dy) >= 4 { segments.append(tick(at: right, tangent: tangent)) }
        return (stroke(segments), middle + normal * 13, middle)
    }

    private static func angle(from first: Point2, to second: Point2, at a: Point2,
                              sweep: Double, in plane: Paper) -> DimensionProjection {
        let center = vector(plane.screen(a)), firstAngle = atan2(first.y, first.x), secondAngle = atan2(second.y, second.x)
        let radius = max(18, min(38, min(simd_length(first), simd_length(second)) * plane.scale * 0.42))
        func at(_ angle: Double, _ radius: Double) -> CGVector { center + CGVector(dx: cos(angle), dy: -sin(angle)) * radius }
        let segments = max(4, Int(ceil(sweep / (.pi / 18))))
        let arc = (0...segments).map { at(firstAngle + Double($0) / Double(segments) * sweep, radius) }
        let path = stroke([arc, [center, at(firstAngle, radius + 4)], [center, at(secondAngle, radius + 4)]])
        return (path, at(firstAngle + sweep / 2, radius + 13), at(firstAngle + sweep / 2, radius))
    }

    private static func tick(at p: CGVector, tangent: CGVector) -> [CGVector] {
        let slant = CGVector(dx: tangent.dx - tangent.dy, dy: tangent.dy + tangent.dx) * 3
        return [p - slant, p + slant]
    }

    private static func stroke(_ segments: [[CGVector]]) -> Path {
        var path = Path()
        for segment in segments { path.addLines(segment.map(point)) }
        return path
    }
}

private func vector(_ point: CGPoint) -> CGVector { CGVector(dx: point.x, dy: point.y) }
private func point(_ vector: CGVector) -> CGPoint { CGPoint(x: vector.dx, y: vector.dy) }
private func + (lhs: CGVector, rhs: CGVector) -> CGVector { CGVector(dx: lhs.dx + rhs.dx, dy: lhs.dy + rhs.dy) }
private func - (lhs: CGVector, rhs: CGVector) -> CGVector { CGVector(dx: lhs.dx - rhs.dx, dy: lhs.dy - rhs.dy) }
private func * (lhs: CGVector, rhs: CGFloat) -> CGVector { CGVector(dx: lhs.dx * rhs, dy: lhs.dy * rhs) }
