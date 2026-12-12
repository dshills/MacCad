import MacCadCore
import MacCadSketch
import SwiftUI
import simd

enum SketchAnnotationID: Hashable {
    case constraint(CADID)
    case reference(CADID, SketchReferenceDimension.Kind)
}

struct SketchReferenceDimension: Equatable {
    enum Kind: Hashable {
        case length, radius

        var constraintKind: SketchConstraint.Kind { self == .length ? .length : .radius }
        var prefix: String { self == .length ? "L " : "R" }
    }

    enum Visibility: CaseIterable, Hashable {
        case selected, all, hidden

        var title: String {
            switch self {
            case .selected: "Selected Geometry"
            case .all: "All Geometry"
            case .hidden: "Hide Measurements"
            }
        }
    }

    let entity: CADID
    let kind: Kind
    let value: Double
    var id: SketchAnnotationID { .reference(entity, kind) }

    func label(in unit: LengthUnit) -> String { "\(kind.prefix)\(Dimensions.format(value, unit: unit)) \(unit.rawValue)" }

    static func measure(in draft: SketchDraft, visibility: Visibility, selection: Set<CADID>) -> [Self] {
        guard visibility != .hidden, visibility == .all || !selection.isEmpty else { return [] }
        let driving = Set(draft.constraints.compactMap { constraint -> SketchAnnotationID? in
            guard case .scalar = constraint.value, let entity = constraint.refs.first?.entityId else { return nil }
            switch constraint.kind {
            case .length: return .reference(entity, .length)
            case .radius: return .reference(entity, .radius)
            default: return nil
            }
        })
        return draft.entities.compactMap { entity in
            guard !entity.construction, visibility == .all || selection.contains(entity.id) else { return nil }
            let reference: Self
            switch entity.curve {
            case .line(let start, let end):
                reference = Self(entity: entity.id, kind: .length, value: simd_distance(start, end))
            case .circle(_, let radius), .arc(_, let radius, _, _):
                reference = Self(entity: entity.id, kind: .radius, value: radius)
            default:
                return nil
            }
            guard reference.value.isFinite, reference.value > 0, !driving.contains(reference.id) else { return nil }
            return reference
        }
    }

    func drivingChoice(in session: SketchSession) -> SketchDraft.ConstraintChoice? {
        guard !session.projectedEntities.contains(entity), !session.linkedEntities.contains(entity),
              kind.constraintKind.acceptsScalar(value) else { return nil }
        return session.draft.constraintChoices(for: [SketchRef(entity, .entity)]).first { $0.kind == kind.constraintKind }
    }

    @MainActor
    func makeDriving(in document: SceneDocument) -> CADID? {
        guard document.canChooseSketchTool, document.sketchTools.tool == .select, !document.isSolvingSketchDraft,
              let session = document.sketch, session.status?.accepted == true,
              let current = Self.measure(in: session.draft, visibility: .selected, selection: [entity]).first,
              current.id == id, let choice = current.drivingChoice(in: session) else { return nil }
        let constraint = CADID()
        document.addSketchConstraint(choice, amount: current.value, id: constraint)
        return constraint
    }
}

struct SketchDimensionMark: Identifiable {
    struct Layout {
        var marks: [SketchDimensionMark] = []
        var hiddenCount = 0
        var hasCrowding = false
    }

    let id: CADID
    let kind: SketchConstraint.Kind
    let label: String
    let labelPosition: CGPoint
    let path: Path
    var crowded = false
    var reference: SketchReferenceDimension?
    var annotationID: SketchAnnotationID { reference?.id ?? .constraint(id) }
    var angular: Bool { kind == .angle }
    var fixedPoint: Bool { kind == .fixPoint }
    var labelSize: CGSize { Self.labelSize(for: kind, label: label) }
    var labelFrame: CGRect { Self.frame(at: labelPosition, size: labelSize) }

    static let relationMarkSize = CGSize(width: 20, height: 18)
    static let canvasLimitPerFamily = 128

    private typealias DimensionProjection = (path: Path, label: CGVector, leader: CGVector)

    private struct Annotation {
        let id: CADID
        let kind: SketchConstraint.Kind
        let label: String
        let positions: [CGPoint]
        let witness: Path
        let leader: CGVector
        var reference: SketchReferenceDimension?

        var annotationID: SketchAnnotationID { reference?.id ?? .constraint(id) }
        var preferred: CGPoint { positions[0] }
        var size: CGSize { labelSize(for: kind, label: label) }

        func mark(at position: CGPoint, withLeader: Bool) -> SketchDimensionMark {
            var path = witness
            if withLeader || kind == .fixPoint { path.addLines([point(leader), position]) }
            return SketchDimensionMark(id: id, kind: kind, label: label, labelPosition: position, path: path, reference: reference)
        }
    }

    static func layout(for sketch: SketchDraft, in plane: Paper, unit: LengthUnit, active: CADID?,
                       avoiding overlays: [CGRect] = []) -> [Self] {
        layout(for: sketch, in: plane, unit: unit, active: active, overlays: overlays,
               manualPositions: [:], references: [], includesConstraints: true, onCanvas: false).marks
    }

    static func canvasLayout(for sketch: SketchDraft, in plane: Paper, unit: LengthUnit, active: CADID?,
                             avoiding overlays: [CGRect] = [], manualPositions: [SketchAnnotationID: Point2] = [:],
                             references: [SketchReferenceDimension] = [], includesConstraints: Bool = true) -> Layout {
        layout(for: sketch, in: plane, unit: unit, active: active, overlays: overlays,
               manualPositions: manualPositions, references: references, includesConstraints: includesConstraints, onCanvas: true)
    }

    private static func layout(for sketch: SketchDraft, in plane: Paper, unit: LengthUnit, active: CADID?,
                               overlays: [CGRect], manualPositions: [SketchAnnotationID: Point2],
                               references: [SketchReferenceDimension], includesConstraints: Bool, onCanvas: Bool) -> Layout {
        let ordered = includesConstraints ? sketch.constraints.filter { $0.kind.hasScalar }
            + sketch.constraints.filter { !$0.kind.hasScalar } : []
        let exclusions = overlays.filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
        var annotations = annotations(for: ordered, in: plane, sketch: sketch, unit: unit, active: active)
        if !references.isEmpty { annotations += referenceAnnotations(references, in: sketch, plane: plane, unit: unit) }
        var hiddenCount = 0
        let viewport = CGRect(origin: .zero, size: plane.size)
        if onCanvas {
            let nearby = viewport.insetBy(dx: -52, dy: -52)
            annotations = annotations.filter { annotation in
                manualPositions[annotation.annotationID] != nil || nearby.contains(annotation.preferred)
                    || viewport.contains(point(annotation.leader))
            }
            let shown = limitedAnnotations(annotations, manualPositions: manualPositions, active: active)
            hiddenCount = annotations.count - shown.count
            annotations = shown
        }
        let workArea = workArea(in: plane)
        func result(_ annotations: [Annotation]) -> Layout {
            let marks = place(annotations, in: plane, sketch: sketch, workArea: workArea, exclusions: exclusions,
                              manualPositions: manualPositions, showCrowding: onCanvas)
            let displayed = Set(marks.map(\.annotationID))
            let unplaced = onCanvas && annotations.contains {
                viewport.contains(point($0.leader)) && !displayed.contains($0.annotationID)
            }
            return Layout(marks: marks, hiddenCount: hiddenCount, hasCrowding: onCanvas && (unplaced || marks.contains(where: \.crowded)))
        }
        let initial = result(annotations)
        // A visible mark must stay under the pointer when it gains emphasis.
        guard let active, !initial.marks.contains(where: { $0.annotationID == .constraint(active) }),
              let index = annotations.firstIndex(where: { $0.annotationID == .constraint(active) }), index > 0 else { return initial }
        annotations.insert(annotations.remove(at: index), at: 0)
        return result(annotations)
    }

    private static func limitedAnnotations(_ annotations: [Annotation], manualPositions: [SketchAnnotationID: Point2],
                                           active: CADID?) -> [Annotation] {
        var counts: [SketchLabelPlacement.Family: Int] = [:]
        var included = Set<SketchAnnotationID>()
        let focus = active.map(SketchAnnotationID.constraint)
        let priority = annotations.filter { manualPositions[$0.annotationID] != nil || $0.annotationID == focus }
        for annotation in priority + annotations {
            let family = annotation.reference == nil ? family(for: annotation.kind) : .references
            guard counts[family, default: 0] < canvasLimitPerFamily,
                  included.insert(annotation.annotationID).inserted else { continue }
            counts[family, default: 0] += 1
        }
        return annotations.filter { included.contains($0.annotationID) }
    }

    private static func place(_ annotations: [Annotation], in plane: Paper, sketch: SketchDraft, workArea: CGRect,
                              exclusions: [CGRect], manualPositions: [SketchAnnotationID: Point2], showCrowding: Bool) -> [Self] {
        let viewport = CGRect(origin: .zero, size: plane.size)
        let visibleHandles = ([plane.screen(.zero)] + sketch.entities.flatMap { entity in
            entity.pointHandles.map { plane.screen($0.position) }
        }).filter(viewport.contains)
        var marks: [Self] = []
        var manuallyPlaced = Set<SketchAnnotationID>()

        func canPlace(_ frame: CGRect) -> Bool {
            workArea.contains(frame) && !marks.contains { $0.labelFrame.intersects(frame) }
                && !exclusions.contains { $0.intersects(frame) }
                && !visibleHandles.contains(where: frame.insetBy(dx: -Paper.pointHitRadius, dy: -Paper.pointHitRadius).contains)
        }

        func addCrowdedAware(_ mark: Self) {
            var mark = mark
            if showCrowding {
                mark.crowded = !canPlace(mark.labelFrame)
                for index in marks.indices where marks[index].labelFrame.intersects(mark.labelFrame) { marks[index].crowded = true }
            }
            marks.append(mark)
        }

        for annotation in annotations {
            let id = annotation.annotationID
            guard let position = manualPositions[id],
                  let displayed = clampedPosition(plane.screen(position), size: annotation.size, in: workArea, avoiding: exclusions) else { continue }
            addCrowdedAware(annotation.mark(at: displayed, withLeader: true))
            manuallyPlaced.insert(id)
        }
        func placeAutomatic(_ group: [Annotation]) -> [Annotation] {
            var deferred: [Annotation] = []
            for annotation in group where !manuallyPlaced.contains(annotation.annotationID) {
                if let position = annotation.positions.first(where: { canPlace(frame(at: $0, size: annotation.size)) }) {
                    marks.append(annotation.mark(at: position, withLeader: false))
                } else { deferred.append(annotation) }
            }
            return deferred.filter { annotation in
                if let position = nearbyPosition(from: annotation.preferred, size: annotation.size, within: workArea,
                                                 avoiding: exclusions, canPlace: canPlace) {
                    marks.append(annotation.mark(at: position, withLeader: annotation.kind.hasScalar))
                    return false
                }
                return showCrowding && viewport.contains(point(annotation.leader))
            }
        }
        // A passive measurement should never displace an automatic driving label.
        let crowded = placeAutomatic(annotations.filter { $0.reference == nil })
            + placeAutomatic(annotations.filter { $0.reference != nil })
        for annotation in crowded {
            let preferred = annotation.preferred
            guard let position = clampedPosition(preferred, size: annotation.size, in: workArea, avoiding: exclusions) else { continue }
            addCrowdedAware(annotation.mark(at: position, withLeader: true))
        }
        return marks
    }

    private static func annotations(for ordered: [SketchConstraint], in plane: Paper,
                                    sketch: SketchDraft, unit: LengthUnit, active: CADID?) -> [Annotation] {
        let curves = Dictionary(uniqueKeysWithValues: sketch.entities.map { ($0.id, $0.curve) })
        var annotations: [Annotation] = []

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
                    annotations.append(Annotation(id: constraint.id, kind: constraint.kind, label: glyph, positions: offsets.map { point(base + $0) },
                                                  witness: witness, leader: base))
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
                guard let curve = curve(0) else { continue }
                projection = radial(curve, in: plane)
                label = "R\(Dimensions.format(amount, unit: unit)) \(unit.rawValue)"
            case .angle:
                guard case .line(let a, let b) = curve(0), case .line(let c, let d) = curve(1) else { continue }
                projection = angle(from: b - a, to: d - c, at: a, sweep: amount, in: plane)
                label = "\(ModelCommand.angleText(amount))°"
            default: continue
            }
            guard let projection else { continue }
            annotations.append(Annotation(id: constraint.id, kind: constraint.kind, label: label, positions: [point(projection.label)],
                                          witness: projection.path, leader: projection.leader))
        }
        return annotations
    }

    private static func referenceAnnotations(_ references: [SketchReferenceDimension], in draft: SketchDraft,
                                             plane: Paper, unit: LengthUnit) -> [Annotation] {
        let curves = Dictionary(uniqueKeysWithValues: draft.entities.map { ($0.id, $0.curve) })
        return references.compactMap { reference in
            guard let curve = curves[reference.entity] else { return nil }
            let projection = if case .line(let start, let end) = curve {
                linear(start, end, in: plane)
            } else {
                radial(curve, in: plane)
            }
            guard let projection else { return nil }
            return Annotation(id: reference.entity, kind: reference.kind.constraintKind, label: "(\(reference.label(in: unit)))",
                              positions: [point(projection.label)], witness: projection.path, leader: projection.leader,
                              reference: reference)
        }
    }

    private static func radial(_ curve: Curve, in plane: Paper) -> DimensionProjection? {
        guard let center = curve.point(.center), let radius = curve.radius else { return nil }
        let direction = if case .arc(_, _, let start, let sweep) = curve { start + sweep / 2 } else { Double.pi / 5 }
        let outward = CGVector(dx: cos(direction), dy: -sin(direction))
        let inner = vector(plane.screen(center)), outer = inner + outward * (radius * plane.scale), tip = outer + outward * 28
        return (stroke([[inner, tip], tick(at: outer, tangent: outward)]), tip + outward * 18, tip)
    }

    static func clampedPosition(_ target: CGPoint, size: CGSize, in plane: Paper, avoiding overlays: [CGRect]) -> CGPoint? {
        let exclusions = overlays.filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
        return clampedPosition(target, size: size, in: workArea(in: plane), avoiding: exclusions)
    }

    private static func workArea(in plane: Paper) -> CGRect {
        CGRect(x: 4, y: 29, width: max(0, plane.size.width - 8), height: max(0, plane.size.height - 80))
    }

    private static func clampedPosition(_ target: CGPoint, size: CGSize, in area: CGRect, avoiding exclusions: [CGRect]) -> CGPoint? {
        guard target.x.isFinite, target.y.isFinite, area.width >= size.width, area.height >= size.height else { return nil }
        let centers = area.insetBy(dx: size.width / 2, dy: size.height / 2)
        let point = CGPoint(x: min(centers.maxX, max(centers.minX, target.x)), y: min(centers.maxY, max(centers.minY, target.y)))
        let canPlace: (CGRect) -> Bool = { frame in !exclusions.contains { $0.intersects(frame) } }
        if canPlace(frame(at: point, size: size)) { return point }
        return nearbyPosition(from: point, size: size, within: area, avoiding: exclusions, canPlace: canPlace)
    }

    static func family(for kind: SketchConstraint.Kind) -> SketchLabelPlacement.Family {
        kind.hasScalar || kind == .fixPoint ? .dimensions : .constraints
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

/// Canvas coordinates belong to the open editor and never enter the sketch draft.
struct SketchLabelPlacement {
    enum Family: CaseIterable, Hashable {
        case dimensions, constraints, references

        var resetTitle: String {
            switch self {
            case .dimensions: "Reset Dimension Labels"
            case .constraints: "Reset Constraint Labels"
            case .references: "Reset Reference Labels"
            }
        }
    }

    enum KeyMove { case left, right, up, down, reset }

    private struct Drag {
        let mark: SketchDimensionMark
        let origin: CGPoint
        var didMove = false
        var preview: Point2?
    }

    private(set) var positions: [SketchAnnotationID: Point2] = [:]
    private var drag: Drag?
    var isDragging: Bool { drag != nil }

    func isPositioned(_ id: SketchAnnotationID) -> Bool {
        positions[id] != nil || (drag?.mark.annotationID == id && drag?.preview != nil)
    }

    var displayedPositions: [SketchAnnotationID: Point2] {
        guard let drag, let preview = drag.preview else { return positions }
        var displayed = positions
        displayed[drag.mark.annotationID] = preview
        return displayed
    }

    mutating func begin(_ mark: SketchDimensionMark, at pointer: CGPoint) {
        drag = Drag(mark: mark, origin: pointer)
    }

    mutating func update(to pointer: CGPoint, in plane: Paper, avoiding overlays: [CGRect]) {
        guard var current = drag else { return }
        let change = CGPoint(x: pointer.x - current.origin.x, y: pointer.y - current.origin.y)
        guard current.didMove || hypot(change.x, change.y) >= 3 else { return }
        current.didMove = true
        let start = current.mark.labelPosition
        let target = CGPoint(x: start.x + change.x, y: start.y + change.y)
        if let clamped = SketchDimensionMark.clampedPosition(target, size: current.mark.labelSize, in: plane, avoiding: overlays) {
            current.preview = plane.world(clamped)
        }
        drag = current
    }

    /// Returns the clicked label. A moved label is committed only to the canvas.
    mutating func finish(at pointer: CGPoint, in plane: Paper, avoiding overlays: [CGRect]) -> SketchDimensionMark? {
        update(to: pointer, in: plane, avoiding: overlays)
        guard let drag else { return nil }
        self.drag = nil
        if let preview = drag.preview { positions[drag.mark.annotationID] = preview }
        return drag.didMove ? nil : drag.mark
    }

    @discardableResult mutating func cancel() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        return true
    }

    mutating func move(_ mark: SketchDimensionMark, by direction: KeyMove, largeStep: Bool,
                       in plane: Paper, avoiding overlays: [CGRect]) {
        cancel()
        let distance: CGFloat = largeStep ? 20 : 2
        var target = mark.labelPosition
        switch direction {
        case .left: target.x -= distance
        case .right: target.x += distance
        case .up: target.y -= distance
        case .down: target.y += distance
        case .reset: positions[mark.annotationID] = nil; return
        }
        if let clamped = SketchDimensionMark.clampedPosition(target, size: mark.labelSize, in: plane, avoiding: overlays) {
            positions[mark.annotationID] = plane.world(clamped)
        }
    }

    mutating func retain(_ ids: Set<SketchAnnotationID>) {
        cancel()
        positions = positions.filter { ids.contains($0.key) }
    }

    mutating func reset(_ ids: Set<SketchAnnotationID>) {
        cancel()
        for id in ids { positions[id] = nil }
    }
}

private func vector(_ point: CGPoint) -> CGVector { CGVector(dx: point.x, dy: point.y) }
private func point(_ vector: CGVector) -> CGPoint { CGPoint(x: vector.dx, y: vector.dy) }
private func + (lhs: CGVector, rhs: CGVector) -> CGVector { CGVector(dx: lhs.dx + rhs.dx, dy: lhs.dy + rhs.dy) }
private func - (lhs: CGVector, rhs: CGVector) -> CGVector { CGVector(dx: lhs.dx - rhs.dx, dy: lhs.dy - rhs.dy) }
private func * (lhs: CGVector, rhs: CGFloat) -> CGVector { CGVector(dx: lhs.dx * rhs, dy: lhs.dy * rhs) }
