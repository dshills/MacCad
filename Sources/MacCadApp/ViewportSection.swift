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

    var axis = Axis.y
    var offset: Double
    var keepPositive = true

    var origin: SIMD3<Double> { axis.normal * offset }

    var viewFromCutSide: Camera.Orientation {
        switch axis {
        case .x: keepPositive ? .left : .right
        case .y: keepPositive ? .front : .back
        case .z: keepPositive ? .bottom : .top
        }
    }

    func equation(relativeTo origin: SIMD3<Double>) -> SIMD4<Float> {
        let keep: Float = keepPositive ? 1 : -1
        return SIMD4(SIMD3<Float>(axis.normal) * keep, Float(origin[axis.rawValue] - offset) * keep)
    }

    func intersects(_ properties: SolidProperties) -> Bool {
        let coordinate = axis.rawValue
        return properties.minimum[coordinate] <= offset && offset <= properties.maximum[coordinate]
    }

    func retains(_ coordinate: Double) -> Bool {
        keepPositive ? coordinate >= offset : coordinate <= offset
    }

    func retainsAny(of properties: SolidProperties) -> Bool {
        let coordinate = axis.rawValue
        return retains(keepPositive ? properties.maximum[coordinate] : properties.minimum[coordinate])
    }

    func retains(_ point: SIMD3<Double>, relativeTo origin: SIMD3<Double>) -> Bool {
        let coordinate = axis.rawValue
        let localOffset = offset - origin[coordinate]
        return keepPositive ? point[coordinate] >= localOffset : point[coordinate] <= localOffset
    }

    func intersection(from a: SIMD3<Double>, to b: SIMD3<Double>, relativeTo origin: SIMD3<Double> = .zero)
        -> SIMD3<Double>? {
        let coordinate = axis.rawValue
        let localOffset = offset - origin[coordinate]
        let da = a[coordinate] - localOffset
        let db = b[coordinate] - localOffset
        guard (da < 0 && db > 0) || (da > 0 && db < 0) else { return nil }
        var point = a + (b - a) * (da / (da - db))
        point[coordinate] = localOffset
        return point + origin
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
