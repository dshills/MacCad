import Foundation
import MacCadCore
import MacCadSketch
import simd

/// The snapshot only retains supports and placements, never an entire evaluation.
struct FlexibleScene: Sendable {
    struct ServiceLine: Sendable, Equatable {
        let points: [SIMD3<Double>]
        let radius: Double
    }
    var services = [ServiceLine]()
    let items: [FlexibleComponent]
    let placements: [CADID: AssemblyRigidPose]

    init(items: [FlexibleComponent], placements: [CADID: AssemblyRigidPose] = [:]) {
        self.items = items; self.placements = placements
    }

    init?(_ part: PartEvaluation, robot: RobotPlayback? = nil) {
        let manifest = part.package.manifest
        if let lines = manifest.robotCell?.routes {
            for (i, line) in lines.enumerated() {
                let path = robot.flatMap { $0.services.indices.contains(i) ? $0.services[i].points : nil }
                if let points = path ?? (try? line.route.solve().points) {
                    services.append(.init(points: points, radius: line.route.radiusMM))
                }
            }
        }
        items = manifest.flexibleComponents ?? []
        guard !items.isEmpty || !services.isEmpty else { return nil }
        placements = part.assembly.placements
    }

    /// Compose preview poses after the solved assembly. In particular, the
    /// offset already includes the translational part of motor playback.
    func posed(_ preview: [CADID: AssemblyRigidPose]) -> [FlexibleComponent] {
        items.compactMap { source in
            var result = source
            for (i, anchor) in source.anchors.enumerated() {
                guard let id = anchor.body else { continue }
                guard let motion = preview[id] else { return nil }
                let placed = placements[id]?.point(anchor.point) ?? anchor.point
                result.anchors[i].point = motion.point(placed)
            }
            return result
        }
    }
}

/// Build a smooth strip directly from the solved support grid or route. The
/// same indexed triangles feed the interactive viewport, stills and movies.
struct FlexibleSurface {
    typealias P = SIMD3<Double>
    struct Vertex {
        let position, normal: P
    }
    private(set) var vertices = [Vertex]()
    private(set) var indices = [UInt32]()

    mutating func append(_ item: FlexibleComponent, _ shape: FlexibleComponent.Shape) {
        if item.kind == .membrane {
            let n = FlexibleComponent.Shape.divisions
            let p = shape.nodes, pitch = n+1
            for i in p.indices {
                let x = i % pitch, y = i / pitch
                let du = p[i + (x < n ? 1 : 0)] - p[i - (x > 0 ? 1 : 0)]
                let dv = p[i + (y < n ? pitch : 0)] - p[i - (y > 0 ? pitch : 0)]
                vertices.append(Vertex(position: p[i], normal: simd_normalize(simd_cross(du,dv))))
                if x > 0, y > 0 { quad(pitch) }
            }
            return
        }
        append(path: shape.path, size: item.radiusMM ?? 1, beltSection: item.kind == .belt ? item : nil)
    }

    mutating func append(path: [P], size: Double, beltSection: FlexibleComponent? = nil) {
        guard path.count > 1 else { return }
        let belt = beltSection != nil
        let first = vertices.count
        var radial: P?
        for (i, p) in path.enumerated() {
            let before = i > 0 ? i-1 : (belt ? path.count-2 : i)
            let after = i+1 < path.count ? i+1 : (belt ? 1 : i)
            let tangent = unit(path[after] - path[before], fallback: [0,0,1])
            if let item = beltSection {
                let axis = simd_normalize(item.axis ?? [0,0,1])
                let x = unit(simd_cross(tangent, axis), fallback: [1,0,0])
                let r = x * size, w = axis * (0.5 * (item.widthMM ?? 8))
                // Separate normals keep all four corners sharp.
                for (d, e, normal) in [(r-w,r+w,x), (r+w,w-r,axis), (w-r,-w-r,-x), (-w-r,r-w,-axis)] {
                    vertices.append(Vertex(position: p+d, normal: normal))
                    vertices.append(Vertex(position: p+e, normal: normal))
                    if i > 0 { quad(8) }
                }
            } else {
                // Transport the previous section to avoid a twist at pitch arcs.
                let seed = radial ?? FlexibleComponent.leastParallel(to: tangent)
                let perpendicular = simd_cross(tangent, FlexibleComponent.leastParallel(to: tangent))
                let y = unit(simd_cross(tangent, seed), fallback: simd_normalize(perpendicular))
                let x = simd_cross(y, tangent)
                radial = x
                for (j, uv) in Self.circle.enumerated() {
                    let normal = x * uv.x + y * uv.y
                    vertices.append(Vertex(position: p + normal * size, normal: normal))
                    if i > 0, j > 0 { quad(Self.circle.count) }
                }
            }
        }
        if !belt {
            let last = vertices.count - Self.circle.count
            for start in [first, last] {
                let axis = start == first ? path[0] - path[1] : path[path.count-1] - path[path.count-2]
                let normal = unit(axis, fallback: [0,0,1])
                let base = UInt32(vertices.count)
                for j in 0..<(Self.circle.count-1) {
                    vertices.append(Vertex(position: vertices[start+j].position, normal: normal))
                    if j > 1 { indices.append(contentsOf: [base,base+UInt32(j-1),base+UInt32(j)]) }
                }
            }
        }
    }

    private static let circle: [SIMD2<Double>] = (0...12).map { i in
        let angle = Double(i) * .pi / 6
        return SIMD2(cos(angle),sin(angle))
    }

    private func unit(_ vector: P, fallback: P) -> P {
        simd_length_squared(vector) > 1e-18 ? simd_normalize(vector) : fallback
    }

    private mutating func quad(_ stride: Int) {
        let d = UInt32(vertices.count - 1), c = d - 1, b = d - UInt32(stride), a = b - 1
        indices.append(contentsOf: [a,b,c, b,d,c])
    }
}

/// Five 16-byte vectors per panel. Keep in sync with MembranePatch in Viewport.metal.
struct MembranePatch {
    let originAndDivisions, across, along, twist, lift: SIMD4<Float>

    init?(item: FlexibleComponent) {
        let p = item.anchors.map(\.point)
        guard let rise = try? item.membraneLift(corners: p) else { return nil }
        let u = p[1] - p[0], v = p[3] - p[0]
        originAndDivisions = SIMD4(SIMD3<Float>(p[0]), Float(FlexibleComponent.Shape.divisions))
        across = SIMD4(SIMD3<Float>(u), 0)
        along = SIMD4(SIMD3<Float>(v), 0)
        twist = SIMD4(SIMD3<Float>(p[2] - p[3] - u), 0)
        lift = SIMD4(SIMD3<Float>(rise), 0)
    }

    static let indices: [UInt16] = {
        let n = FlexibleComponent.Shape.divisions
        var values = [UInt16]()
        for row in 0..<n {
            for column in 0..<n {
                let a = UInt16(row * (n + 1) + column), b = a + 1
                let c = a + UInt16(n + 1), d = c + 1
                values.append(contentsOf: [a,b,c, b,d,c])
            }
        }
        return values
    }()
}
