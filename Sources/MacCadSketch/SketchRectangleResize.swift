import simd

/// A closed rectangular region made from four whole, editable source lines.
public struct SketchRectangleResize: Sendable {
    private static let unitCorners = [Point2(0, 0), Point2(1, 0), Point2(1, 1), Point2(0, 1)]

    private struct Side: Sendable {
        let id: CADID
        let start: Int, end: Int
        var axis: Int { unitCorners[start].y == unitCorners[end].y ? 0 : 1 }
    }

    private let sides: [Side]
    private let lower: Point2
    public let size: Point2
    public var edgeIDs: Set<CADID> { Set(sides.map(\.id)) }

    public static func find(in sketch: SketchDraft, selection: [SketchRef]) throws -> Self {
        guard sketch.entities.count <= 512 else {
            throw SketchError.invalid("Rectangle resize supports sketches with up to 512 entities.")
        }
        let regions = try SketchRegions.find(in: sketch)
        let curves = Dictionary(sketch.entities.map { ($0.id, $0.curve) }, uniquingKeysWith: { first, _ in first })
        guard curves.count == sketch.entities.count else { throw SketchError.invalid("The sketch has duplicate curve identities.") }
        var useCount: [CADID: Int] = [:]
        for region in regions { for id in Set(region.reference.spans.map(\.curve)) { useCount[id, default: 0] += 1 } }
        let candidates = regions.compactMap { Self(region: $0, curves: curves, useCount: useCount, selection: selection) }
        guard candidates.count == 1, let rectangle = candidates.first else {
            throw SketchError.invalid("Select one closed, axis-aligned rectangle made from four whole lines. Nested or shared boundaries are ambiguous.")
        }
        if sketch.angledRectangles().contains(where: { Set($0.edgeIDs) == rectangle.edgeIDs }) {
            throw SketchError.invalid("Edit the rectangle's driving width and height to preserve its angle.")
        }
        return rectangle
    }

    private init?(region: SketchRegion, curves: [CADID: Curve], useCount: [CADID: Int], selection: [SketchRef]) {
        let spans = region.reference.spans, ids = Set(spans.map(\.curve))
        guard region.boundaries.count == 1, spans.count == 4, ids.count == 4,
              ids.allSatisfy({ useCount[$0] == 1 }), selection.allSatisfy({
                  $0.entityId.map(ids.contains) == true && ($0.role == .entity || $0.role.isEndpoint)
              }) else { return nil }

        var lines: [(id: CADID, start: Point2, end: Point2)] = []
        for (span, boundary) in zip(spans, region.draft.entities) {
            guard case .line(let start, let end)? = curves[span.curve], case .line(let a, let b) = boundary.curve,
                  (SketchGeometry2D.near(start, a) && SketchGeometry2D.near(end, b))
                    || (SketchGeometry2D.near(start, b) && SketchGeometry2D.near(end, a)) else { return nil }
            lines.append((span.curve, start, end))
        }
        let vertices = lines.flatMap { [$0.start, $0.end] }
        let lower = vertices.reduce(vertices[0], simd_min), upper = vertices.reduce(vertices[0], simd_max), size = upper - lower
        guard SketchConstraint.linearDimensionRange.contains(size.x), SketchConstraint.linearDimensionRange.contains(size.y) else { return nil }
        let corners = Self.unitCorners.map { lower + $0 * size }
        var sides: [Side] = [], cornerPairs: Set<Set<Int>> = []
        for (id, start, end) in lines {
            guard let a = corners.firstIndex(where: { SketchGeometry2D.near($0, start) }),
                  let b = corners.firstIndex(where: { SketchGeometry2D.near($0, end) }),
                  abs(a - b) == 1 || abs(a - b) == 3, cornerPairs.insert([a, b]).inserted else { return nil }
            sides.append(.init(id: id, start: a, end: b))
        }
        self.lower = lower; self.size = size; self.sides = sides
    }

    public func resized(_ sketch: SketchDraft, to size: Point2, parameterBound: Set<CADID>, unavailable: Set<CADID>) throws -> SketchDraft {
        let range = SketchConstraint.linearDimensionRange
        guard range.contains(size.x), range.contains(size.y) else {
            throw SketchError.invalid("Enter a width and height from 0.001 to 200,000 mm.")
        }
        let ids = edgeIDs, unavailable = unavailable.union(sketch.linkedGeneratedEntities)
        guard ids.isDisjoint(with: unavailable) else {
            throw SketchError.invalid("Make linked or projected rectangle edges independent before resizing them.")
        }
        let sidesByID = Dictionary(uniqueKeysWithValues: sides.map { ($0.id, $0) })
        let sourceEdges = sketch.entities.filter { ids.contains($0.id) }
        guard sourceEdges.count == 4, sourceEdges.allSatisfy({ edge in
            guard case .line(let start, let end) = edge.curve, let side = sidesByID[edge.id] else { return false }
            return SketchGeometry2D.near(start, lower + Self.unitCorners[side.start] * self.size)
                && SketchGeometry2D.near(end, lower + Self.unitCorners[side.end] * self.size)
        }) else { throw SketchError.invalid("The rectangle changed. Select its current edges to resize it.") }

        var connections: [SketchRef: [SketchRef]] = [:]
        for constraint in sketch.constraints where constraint.kind == .coincident && constraint.refs.count == 2 {
            addUndirectedEdge(constraint.refs[0], constraint.refs[1], to: &connections)
        }
        let refsByCorner = (0..<4).map { corner in
            sides.compactMap { $0.start == corner ? $0.id.ref(.start) : ($0.end == corner ? $0.id.ref(.end) : nil) }
        }
        let connected = refsByCorner.map { reachable(from: $0[0], through: connections) }
        let cornerAliases = zip(refsByCorner, connected).map { refs, existing in
            existing.contains(refs[1]) ? existing : existing.union(reachable(from: refs[1], through: connections))
        }
        let aliases = Set(cornerAliases.joined()), centerGuide = centeredAnchor(in: sketch, corners: cornerAliases)
        let guideID = centerGuide?.ref.entityId
        if let guideID, unavailable.contains(guideID) {
            throw SketchError.invalid("Make the rectangle's linked positioning guide independent before resizing it.")
        }
        let anchor = fixedAnchor(in: sketch, corners: cornerAliases, guide: centerGuide)
        var draft = sketch, dimensioned = Set<Int>()
        for index in draft.constraints.indices {
            let constraint = draft.constraints[index]
            guard constraint.refs.contains(where: {
                $0.entityId.map { ids.contains($0) || $0 == guideID } == true || ($0 != .origin && aliases.contains($0))
            }) else { continue }
            guard !parameterBound.contains(constraint.id) else {
                throw SketchError.invalid("The rectangle uses a parameter-bound dimension or position. Edit the parameter to preserve the link.")
            }
            if constraint.kind.hasScalar {
                guard constraint.kind == .length, let id = constraint.refs.first?.entityId, let side = sidesByID[id] else {
                    throw SketchError.invalid("The rectangle has a driving \(constraint.kind.title) dimension. Edit that dimension directly to preserve it.")
                }
                draft.constraints[index].value = .scalar(size[side.axis]); dimensioned.insert(side.axis)
            }
        }

        let origin = anchor.map { $0.position - $0.unitPosition * size } ?? lower
        let corners = Self.unitCorners.map { origin + $0 * size }
        guard corners.allSatisfy(sketch.coordinateSpace.contains) else {
            throw SketchError.invalid("The resized rectangle would exceed the sketch coordinate limits.")
        }
        for index in draft.entities.indices {
            let id = draft.entities[index].id
            if let side = sidesByID[id] { draft.entities[index].curve = .line(corners[side.start], corners[side.end]) }
            else if let centerGuide, id == centerGuide.ref.entityId {
                draft.entities[index].curve = .line(corners[centerGuide.start], corners[centerGuide.end])
            }
        }
        // A parallel or perpendicular chain already aligns every line it joins to an axis-constrained one.
        var directions: [SketchRef: [SketchRef]] = [:], aligned = Set<SketchRef>()
        for constraint in draft.constraints {
            switch constraint.kind {
            case .horizontal, .vertical: aligned.formUnion(constraint.refs)
            case .parallel, .perpendicular:
                if constraint.refs.count == 2 { addUndirectedEdge(constraint.refs[0], constraint.refs[1], to: &directions) }
            default: break
            }
        }
        for side in sides {
            let ref = side.id.ref(.entity)
            if aligned.isDisjoint(with: reachable(from: ref, through: directions)) {
                draft.constraints.append(.init(side.axis == 0 ? .horizontal : .vertical, [ref])); aligned.insert(ref)
            }
            if dimensioned.insert(side.axis).inserted { draft.constraints.append(.init(.length, [ref], .scalar(size[side.axis]))) }
        }
        for (refs, existing) in zip(refsByCorner, connected) where !existing.contains(refs[1]) {
            draft.constraints.append(.init(.coincident, refs))
        }
        guard draft != sketch else { throw SketchError.invalid("The rectangle already has these dimensions.") }
        return draft
    }

    private struct CenterGuide { let ref: SketchRef; let start: Int, end: Int }

    private func centeredAnchor(in sketch: SketchDraft, corners: [Set<SketchRef>]) -> CenterGuide? {
        let fixed = Set(sketch.constraints.filter { $0.kind == .fixPoint }.compactMap(\.refs.first))
        let locations = Self.unitCorners.map { lower + $0 * size }
        for entity in sketch.entities where entity.construction && fixed.contains(entity.ref(.entity)) {
            guard case .line(let start, let end) = entity.curve,
                  let a = locations.firstIndex(where: { SketchGeometry2D.near($0, start) }),
                  let b = locations.firstIndex(where: { SketchGeometry2D.near($0, end) }), abs(a - b) == 2,
                  corners[a].contains(entity.ref(.start)) else { continue }
            let endRef = entity.ref(.end)
            let axes = Set(sketch.constraints.filter {
                $0.refs.count == 2 && $0.refs.contains(endRef) && $0.refs.contains(where: { corners[b].contains($0) && $0 != endRef })
            }.map(\.kind))
            if corners[b].contains(endRef) || axes.isSuperset(of: [.horizontalAlignment, .verticalAlignment]) {
                return CenterGuide(ref: entity.ref(.entity), start: a, end: b)
            }
        }
        return nil
    }

    private func fixedAnchor(in sketch: SketchDraft, corners: [Set<SketchRef>], guide: CenterGuide?) -> (position: Point2, unitPosition: Point2)? {
        if let corner = corners.firstIndex(where: { $0.contains(.origin) }) { return (.zero, Self.unitCorners[corner]) }
        for constraint in sketch.constraints where constraint.kind == .fixPoint {
            guard let ref = constraint.refs.first, case .point(let point) = constraint.value else { continue }
            if let corner = corners.firstIndex(where: { $0.contains(ref) }) { return (point, Self.unitCorners[corner]) }
            if ref == guide?.ref { return (point, Point2(0.5, 0.5)) }
            if ref.role == .entity, let side = sides.first(where: { $0.id == ref.entityId }) {
                return (point, (Self.unitCorners[side.start] + Self.unitCorners[side.end]) / 2)
            }
        }
        return nil
    }
}
