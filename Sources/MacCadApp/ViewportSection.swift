import Foundation
import MacCadCore
import MacCadSketch
import simd

struct ViewportSection: Equatable {
    enum Axis: Int, CaseIterable {
        case x, y, z
        var label: String {
            switch self {
            case .x: "YZ"
            case .y: "XZ"
            case .z: "XY"
            }
        }
        var normal: SIMD3<Double> { var d = SIMD3<Double>.zero; d[rawValue] = 1; return d }
        func extent(of bodies: [SolidProperties]) -> ClosedRange<Double>? {
            guard let low = bodies.map({ $0.minimum[rawValue] }).min(),
                  let high = bodies.map({ $0.maximum[rawValue] }).max(), low < high else { return nil }
            return low...high
        }
    }

    enum Plane: Equatable {
        case axis(Axis)
        case face(origin: SIMD3<Double>, inward: SIMD3<Double>)
        var reference: SIMD3<Double> {
            switch self {
            case .axis: .zero
            case .face(let origin, _): origin
            }
        }
        var normal: SIMD3<Double> {
            switch self {
            case .axis(let axis): axis.normal
            case .face(_, let inward): inward
            }
        }
    }

    let plane: Plane
    var offset: Double
    var keepPositive = true

    init(axis: Axis = .y, offset: Double, keepPositive: Bool = true) {
        self.init(plane: .axis(axis), offset: offset, keepPositive: keepPositive)
    }

    init(plane: Plane, offset: Double, keepPositive: Bool = true) {
        self.plane = plane; self.offset = offset; self.keepPositive = keepPositive
    }

    static func aligned(to face: (origin: SIMD3<Double>, normal: SIMD3<Double>), on bounds: SolidProperties,
                        offset: Double = 0, keepPositive: Bool = true) -> Self {
        let inward = -face.normal
        let center = (bounds.minimum + bounds.maximum) * 0.5
        let origin = center + simd_dot(face.origin - center, inward) * inward
        return Self(plane: .face(origin: origin, inward: inward), offset: offset, keepPositive: keepPositive)
    }

    var axis: Axis? { if case .axis(let axis) = plane { return axis }; return nil }
    var normal: SIMD3<Double> { plane.normal }
    var origin: SIMD3<Double> { plane.reference + normal * offset }
    var cutSide: SIMD3<Double> { keepPositive ? -normal : normal }

    static func framingRegion(in pane: CGRect, avoiding controls: CGRect) -> CGRect {
        guard !controls.isEmpty else { return pane }
        let obstruction = pane.intersection(controls.insetBy(dx: -8, dy: -8))
        guard !obstruction.isEmpty else { return pane }
        let left = CGRect(x: pane.minX, y: pane.minY, width: obstruction.minX - pane.minX, height: pane.height)
        let below = CGRect(x: pane.minX, y: obstruction.maxY, width: pane.width, height: pane.maxY - obstruction.maxY)
        let region = min(left.width, left.height) > min(below.width, below.height) ? left : below
        return region.isEmpty ? pane : region
    }

    func coordinate(of point: SIMD3<Double>) -> Double { simd_dot(point - plane.reference, normal) }

    func equation(relativeTo origin: SIMD3<Double>) -> SIMD4<Double> {
        let keep: Double = keepPositive ? 1 : -1
        return SIMD4(normal * keep, (coordinate(of: origin) - offset) * keep)
    }

    private func projectionExtrema(of properties: SolidProperties) -> (SIMD3<Double>, SIMD3<Double>) {
        var low = properties.minimum, high = properties.maximum
        for i in 0..<3 where normal[i] < 0 { low[i] = properties.maximum[i]; high[i] = properties.minimum[i] }
        return (low, high)
    }

    func extent(of properties: SolidProperties) -> ClosedRange<Double> {
        if let axis { return properties.minimum[axis.rawValue]...properties.maximum[axis.rawValue] }
        let (low, high) = projectionExtrema(of: properties)
        return coordinate(of: low)...coordinate(of: high)
    }

    func extent(of bodies: [SolidProperties]) -> ClosedRange<Double>? {
        let ranges = bodies.map { extent(of: $0) }
        guard let low = ranges.map(\.lowerBound).min(), let high = ranges.map(\.upperBound).max(),
              low < high else { return nil }
        return low...high
    }

    func intersects(_ properties: SolidProperties) -> Bool { extent(of: properties).contains(offset) }

    func sampleOrigin(in properties: SolidProperties) -> SIMD3<Double> {
        let point = origin
        if simd_reduce_max(simd_abs(point)) <= 100_000 { return point }
        // Keep the plane origin inside the kernel range when moving along a face normal.
        let (low, high) = projectionExtrema(of: properties)
        let span = simd_dot(high - low, normal)
        guard span > 0 else { return low }
        let fraction = min(1, max(0, (offset - coordinate(of: low)) / span))
        return simd_clamp(low + (high - low) * fraction, properties.minimum, properties.maximum)
    }

    func retains(_ coordinate: Double) -> Bool { keepPositive ? coordinate >= offset : coordinate <= offset }

    func retainsAny(of properties: SolidProperties) -> Bool {
        let extent = extent(of: properties)
        return retains(keepPositive ? extent.upperBound : extent.lowerBound)
    }

    func hasVisibleGeometry(in bodies: [SolidProperties]) -> Bool { bodies.contains { retainsAny(of: $0) } }

    func retains(_ point: SIMD3<Double>, relativeTo origin: SIMD3<Double>) -> Bool {
        let distance = signedDistance(of: point, localOffset: offset - coordinate(of: origin))
        return keepPositive ? distance >= 0 : distance <= 0
    }

    func project(_ point: SIMD3<Double>) -> SIMD3<Double> {
        axis != nil ? pointOnPlane(point, localOffset: offset) : point + (offset - coordinate(of: point)) * normal
    }

    private func signedDistance(of point: SIMD3<Double>, localOffset: Double) -> Double {
        (axis.map { point[$0.rawValue] } ?? simd_dot(point, normal)) - localOffset
    }

    private func pointOnPlane(_ point: SIMD3<Double>, localOffset: Double) -> SIMD3<Double> {
        if let axis { var p = point; p[axis.rawValue] = localOffset; return p }
        return point + (localOffset - simd_dot(point, normal)) * normal
    }

    private func crossing(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ da: Double, _ db: Double,
                          localOffset: Double, origin: SIMD3<Double>) -> SIMD3<Double>? {
        guard (da < 0 && db > 0) || (da > 0 && db < 0) else { return nil }
        return pointOnPlane(a + (b - a) * (da / (da - db)), localOffset: localOffset) + origin
    }

    func intersection(from a: SIMD3<Double>, to b: SIMD3<Double>, relativeTo origin: SIMD3<Double> = .zero) -> SIMD3<Double>? {
        let localOffset = offset - coordinate(of: origin)
        return crossing(a, b, signedDistance(of: a, localOffset: localOffset),
                        signedDistance(of: b, localOffset: localOffset), localOffset: localOffset, origin: origin)
    }

    func includeVisibleExtrema<Points: Collection>(of points: Points, relativeTo origin: SIMD3<Double>,
                                                  closed: Bool = false, in include: (SIMD3<Double>) -> Void)
        where Points.Element == SIMD3<Double> {
        guard let first = points.first else { return }
        let localOffset = offset - coordinate(of: origin)
        let firstD = signedDistance(of: first, localOffset: localOffset)
        var prev = first, prevD = firstD
        for point in points {
            let d = signedDistance(of: point, localOffset: localOffset)
            if keepPositive ? d >= 0 : d <= 0 { include(point + origin) }
            if let hit = crossing(prev, point, prevD, d, localOffset: localOffset, origin: origin) { include(hit) }
            prev = point; prevD = d
        }
        if closed, let hit = crossing(prev, first, prevD, firstD, localOffset: localOffset, origin: origin) { include(hit) }
    }

    func includeVisibleExtrema(of mesh: DisplayMesh, in include: (SIMD3<Double>) -> Void) {
        let localOffset = offset - coordinate(of: mesh.origin)
        func classify<S: Sequence>(_ points: S, count: Int) -> ([Double], Bool) where S.Element == SIMD3<Double> {
            var distances: [Double] = []
            distances.reserveCapacity(count)
            var retained = false, clipped = false
            for point in points {
                let d = signedDistance(of: point, localOffset: localOffset)
                distances.append(d)
                if keepPositive ? d >= 0 : d <= 0 { retained = true; include(mesh.worldPoint(point)) } else { clipped = true }
            }
            return (distances, retained && clipped)
        }
        func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ da: Double, _ db: Double) {
            if let hit = crossing(a, b, da, db, localOffset: localOffset, origin: mesh.origin) { include(hit) }
        }
        let (vd, vStraddles) = classify(mesh.vertices.lazy.map(\.position), count: mesh.vertices.count)
        if vStraddles {
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let ia = Int(mesh.indices[i]), ib = Int(mesh.indices[i + 1]), ic = Int(mesh.indices[i + 2])
                let a = mesh.vertices[ia].position, b = mesh.vertices[ib].position, c = mesh.vertices[ic].position
                cross(a, b, vd[ia], vd[ib]); cross(b, c, vd[ib], vd[ic]); cross(c, a, vd[ic], vd[ia])
            }
        }
        let (ed, eStraddles) = classify(mesh.edgePoints, count: mesh.edgePoints.count)
        if eStraddles {
            for edge in mesh.edges {
                for i in edge.points.dropLast() { cross(mesh.edgePoints[i], mesh.edgePoints[i + 1], ed[i], ed[i + 1]) }
            }
        }
    }
}

/// Each intersected body contributes once, even where two parts overlap.
struct SectionTotals {
    private(set) var area = 0.0
    private(set) var perimeter: Double? = 0
    private(set) var centroid: SIMD3<Double>?
    private(set) var moments: SectionMoments?

    mutating func include(_ surface: SectionSurface) {
        let previousArea = area
        area += surface.area
        if let previous = centroid {
            let delta = surface.centroid - previous
            let fraction = surface.area / area
            if let added = surface.moments {
                moments = moments?.combining(added, delta: delta, reducedArea: previousArea * fraction)
            } else { moments = nil }
            centroid = previous + delta * fraction
        } else {
            centroid = surface.centroid
            moments = surface.moments
        }
        if let length = surface.perimeter, let prior = perimeter { perimeter = prior + length }
        else { perimeter = nil }
    }
}

struct ViewportSectionGeometry {
    struct Slice {
        let body: BodyVersion
        let surface: SectionSurface
        var mesh: DisplayMesh { surface.mesh }
        var area: Double { surface.area }
    }
    let id = UUID()
    let surfaces: [Slice]

    func principalMarker(focusing body: CADID?) -> PrincipalMarker? {
        var totals = SectionTotals()
        if let body, let selected = surfaces.first(where: { $0.body.bodyId == body }) {
            totals.include(selected.surface)
        } else {
            for item in surfaces { totals.include(item.surface) }
        }
        guard let axes = totals.moments?.principalAxes, let center = totals.centroid else { return nil }
        return PrincipalMarker(center: center, axes: axes)
    }

    struct PrincipalMarker: Sendable {
        let center: SIMD3<Double>
        let axes: SectionMoments.PrincipalAxes
    }

    func centroid(focusing body: CADID?) -> SIMD3<Double>? {
        if let body, let selected = surfaces.first(where: { $0.body.bodyId == body }) {
            return selected.surface.centroid
        }
        return surfaces.reduce(into: SectionTotals()) { $0.include($1.surface) }.centroid
    }
}
