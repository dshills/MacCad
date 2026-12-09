import Foundation
import MacCadCore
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

        var normal: SIMD3<Double> {
            var direction = SIMD3<Double>.zero
            direction[rawValue] = 1
            return direction
        }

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
        self.plane = plane
        self.offset = offset
        self.keepPositive = keepPositive
    }

    var axis: Axis? {
        if case .axis(let axis) = plane { return axis }
        return nil
    }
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

    func coordinate(of point: SIMD3<Double>) -> Double {
        simd_dot(point - plane.reference, normal)
    }

    func equation(relativeTo origin: SIMD3<Double>) -> SIMD4<Double> {
        let keep: Double = keepPositive ? 1 : -1
        return SIMD4(normal * keep, (coordinate(of: origin) - offset) * keep)
    }

    private func projectionExtrema(of properties: SolidProperties) -> (SIMD3<Double>, SIMD3<Double>) {
        var low = properties.minimum
        var high = properties.maximum
        for index in 0..<3 where normal[index] < 0 {
            low[index] = properties.maximum[index]
            high[index] = properties.minimum[index]
        }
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

    func intersects(_ properties: SolidProperties) -> Bool {
        extent(of: properties).contains(offset)
    }

    func sampleOrigin(in properties: SolidProperties) -> SIMD3<Double> {
        let point = origin
        if abs(point.x) <= 100_000, abs(point.y) <= 100_000, abs(point.z) <= 100_000 { return point }
        // Use an equivalent point within the body's bounds if moving along
        // the face normal places the original plane origin outside the kernel range.
        let (low, high) = projectionExtrema(of: properties)
        let span = simd_dot(high - low, normal)
        guard span > 0 else { return low }
        let fraction = min(1, max(0, (offset - coordinate(of: low)) / span))
        return simd_clamp(low + (high - low) * fraction, properties.minimum, properties.maximum)
    }

    func retains(_ coordinate: Double) -> Bool {
        keepPositive ? coordinate >= offset : coordinate <= offset
    }

    func retainsAny(of properties: SolidProperties) -> Bool {
        let extent = extent(of: properties)
        return retains(keepPositive ? extent.upperBound : extent.lowerBound)
    }

    func retains(_ point: SIMD3<Double>, relativeTo origin: SIMD3<Double>) -> Bool {
        let localOffset = offset - coordinate(of: origin)
        let projection = simd_dot(point, normal)
        return keepPositive ? projection >= localOffset : projection <= localOffset
    }

    func project(_ point: SIMD3<Double>) -> SIMD3<Double> {
        if axis != nil { return pointOnPlane(point, localOffset: offset) }
        return point + (offset - coordinate(of: point)) * normal
    }

    private func pointOnPlane(_ point: SIMD3<Double>, localOffset: Double) -> SIMD3<Double> {
        if let axis {
            var projected = point
            projected[axis.rawValue] = localOffset
            return projected
        }
        return point + (localOffset - simd_dot(point, normal)) * normal
    }

    func intersection(from a: SIMD3<Double>, to b: SIMD3<Double>, relativeTo origin: SIMD3<Double> = .zero)
        -> SIMD3<Double>? {
        let localOffset = offset - coordinate(of: origin)
        let da = simd_dot(a, normal) - localOffset
        let db = simd_dot(b, normal) - localOffset
        guard (da < 0 && db > 0) || (da > 0 && db < 0) else { return nil }
        return pointOnPlane(a + (b - a) * (da / (da - db)), localOffset: localOffset) + origin
    }

    func includeVisibleExtrema<Points: Collection>(of points: Points, relativeTo origin: SIMD3<Double>,
                                                  closed: Bool = false, in include: (SIMD3<Double>) -> Void)
        where Points.Element == SIMD3<Double> {
        guard let first = points.first else { return }
        var previous = first
        for point in points {
            if retains(point, relativeTo: origin) { include(point + origin) }
            if let crossing = intersection(from: previous, to: point, relativeTo: origin) { include(crossing) }
            previous = point
        }
        if closed, let crossing = intersection(from: previous, to: first, relativeTo: origin) { include(crossing) }
    }

    func includeVisibleExtrema(of mesh: DisplayMesh, in include: (SIMD3<Double>) -> Void) {
        func keep(_ point: SIMD3<Double>) {
            if retains(point, relativeTo: mesh.origin) { include(mesh.worldPoint(point)) }
        }
        func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) {
            if let point = intersection(from: a, to: b, relativeTo: mesh.origin) { include(point) }
        }
        for vertex in mesh.vertices { keep(vertex.position) }
        for index in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[index])].position
            let b = mesh.vertices[Int(mesh.indices[index + 1])].position
            let c = mesh.vertices[Int(mesh.indices[index + 2])].position
            cross(a, b)
            cross(b, c)
            cross(c, a)
        }
        for point in mesh.edgePoints { keep(point) }
        for edge in mesh.edges {
            for index in edge.points.dropLast() { cross(mesh.edgePoints[index], mesh.edgePoints[index + 1]) }
        }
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
}
