import CoreGraphics
import MacCadCore
import simd

enum ViewportPick {
    private struct Hit {
        let pick: SceneDocument.Pick
        let distance: Float
        let depth: Float
        let location: SIMD2<Float>
    }

    private struct Triangle {
        let a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>

        func depth(at point: SIMD2<Float>) -> Float? {
            let v = SIMD2(b.x - a.x, b.y - a.y), w = SIMD2(c.x - a.x, c.y - a.y)
            let d = point - SIMD2(a.x, a.y)
            let determinant = v.x * w.y - v.y * w.x
            guard abs(determinant) > 1e-6 else { return nil }
            let u = (d.x * w.y - d.y * w.x) / determinant
            let t = (v.x * d.y - v.y * d.x) / determinant
            guard u >= 0, t >= 0, u + t <= 1 else { return nil }
            return a.z + (b.z - a.z) * u + (c.z - a.z) * t
        }
    }

    // Large triangles are stored once rather than repeated across many tiles.
    private struct OcclusionIndex {
        private struct Tile: Hashable { let x: Int; let y: Int }
        private let tileSize: Float = 48
        private var tiles: [Tile: [Triangle]] = [:]
        private var broad: [Triangle] = []

        mutating func add(_ triangle: Triangle) {
            let minX = Int(floor(min(triangle.a.x, triangle.b.x, triangle.c.x) / tileSize))
            let maxX = Int(floor(max(triangle.a.x, triangle.b.x, triangle.c.x) / tileSize))
            let minY = Int(floor(min(triangle.a.y, triangle.b.y, triangle.c.y) / tileSize))
            let maxY = Int(floor(max(triangle.a.y, triangle.b.y, triangle.c.y) / tileSize))
            if (maxX - minX + 1) * (maxY - minY + 1) > 48 {
                broad.append(triangle)
                return
            }
            for x in minX...maxX {
                for y in minY...maxY { tiles[Tile(x: x, y: y), default: []].append(triangle) }
            }
        }

        func depth(at point: SIMD2<Float>) -> Float {
            let tile = Tile(x: Int(floor(point.x / tileSize)), y: Int(floor(point.y / tileSize)))
            let small = tiles[tile]?.lazy.compactMap { $0.depth(at: point) }.min() ?? 1
            let large = broad.lazy.compactMap { $0.depth(at: point) }.min() ?? 1
            return min(small, large)
        }
    }

    private static let clippingPlanes: [SIMD4<Float>] = [
        SIMD4(1, 0, 0, 1), SIMD4(-1, 0, 0, 1), SIMD4(0, 1, 0, 1),
        SIMD4(0, -1, 0, 1), SIMD4(0, 0, 1, 0), SIMD4(0, 0, -1, 1)
    ]

    static func find(point: SIMD2<Float>, size: CGSize, camera: Camera, bodies: [EvaluatedBody],
                     kind: SceneDocument.Pick.Kind?, target: BodyVersion?) -> SceneDocument.Pick? {
        guard size.width > 0, size.height > 0 else { return nil }
        let transform = camera.matrix(aspect: Float(size.width / size.height))
        func screen(_ clip: SIMD4<Float>) -> SIMD3<Float>? {
            guard clip.w > 0 else { return nil }
            let ndc = clip / clip.w
            return SIMD3((ndc.x + 1) * Float(size.width) / 2, (ndc.y + 1) * Float(size.height) / 2, ndc.z)
        }
        var surfaces: [Hit] = []
        var occlusion = OcclusionIndex()
        var edges: [Hit] = []
        var corners: [Hit] = []
        for body in bodies {
            let eligible = target == nil || body.version == target
            let mesh = body.scene.mesh
            let vertices = mesh.vertices.map { transform * SIMD4($0.position, 1) }
            for index in mesh.faceKeys.indices {
                let offset = index * 3
                let input = (offset..<(offset + 3)).map { vertices[Int(mesh.indices[$0])] }
                let polygon = clipPolygon(input).compactMap(screen)
                guard let first = polygon.first, polygon.count >= 3 else { continue }
                for (a, b) in zip(polygon.dropFirst(), polygon.dropFirst(2)) {
                    let triangle = Triangle(a: first, b: a, c: b)
                    occlusion.add(triangle)
                    if eligible, let depth = triangle.depth(at: point) {
                        let key = mesh.faceReferences[mesh.faceKeys[index]] ?? ""
                        surfaces.append(Hit(pick: .init(kind: .face, version: body.version, key: key),
                                            distance: 0, depth: depth, location: point))
                    }
                }
            }
            guard kind != .face, eligible else { continue }
            if kind != .edge {
                for (index, corner) in mesh.corners.enumerated() {
                    let clip = transform * SIMD4(corner, 1)
                    guard clippingPlanes.allSatisfy({ simd_dot($0, clip) >= 0 }), let projected = screen(clip) else { continue }
                    let position = SIMD2(projected.x, projected.y)
                    let distance = simd_distance(point, position)
                    if distance <= 8 {
                        let key = mesh.vertexReferences[UInt32(index + 1)] ?? ""
                        corners.append(Hit(pick: .init(kind: .vertex, version: body.version, key: key),
                                           distance: distance, depth: projected.z, location: position))
                    }
                }
            }
            guard kind != .vertex else { continue }
            for edge in mesh.edges {
                let key = mesh.edgeReferences[edge.key] ?? ""
                let points = mesh.edgePoints[edge.points].map { transform * SIMD4($0, 1) }
                for (first, last) in zip(points, points.dropFirst()) {
                    guard let (clipA, clipB) = clipSegment(first, last), let a = screen(clipA), let b = screen(clipB) else { continue }
                    let v = SIMD2(b.x - a.x, b.y - a.y), origin = SIMD2(a.x, a.y)
                    let t = min(1, max(0, simd_dot(point - origin, v) / max(0.00001, simd_dot(v, v))))
                    let position = origin + t * v
                    let distance = simd_distance(point, position)
                    if distance <= 8 {
                        edges.append(Hit(pick: .init(kind: .edge, version: body.version, key: key), distance: distance,
                                         depth: a.z + (b.z - a.z) * t, location: position))
                    }
                }
            }
        }
        let candidates: [Hit] = switch kind {
        case .vertex: corners
        case .edge: edges
        case .face: surfaces
        case nil: corners + edges + surfaces
        }
        let epsilon: Float = 0.00008
        let visible = candidates.filter { $0.depth <= occlusion.depth(at: $0.location) + epsilon }
        guard let nearest = visible.map(\.distance).min() else { return nil }
        let priority = SceneDocument.Pick.Kind.allCases
        return visible.filter { $0.distance <= nearest + 1 }.min { left, right in
            if abs(left.depth - right.depth) > epsilon { return left.depth < right.depth }
            if left.pick.kind != right.pick.kind {
                return priority.firstIndex(of: left.pick.kind)! < priority.firstIndex(of: right.pick.kind)!
            }
            if left.pick.version.bodyId != right.pick.version.bodyId {
                return left.pick.version.bodyId < right.pick.version.bodyId
            }
            return left.pick.key < right.pick.key
        }?.pick
    }

    private static func clipPolygon(_ input: [SIMD4<Float>]) -> [SIMD4<Float>] {
        var polygon = input
        for plane in clippingPlanes {
            guard var previous = polygon.last else { break }
            let vertices = polygon
            polygon.removeAll(keepingCapacity: true)
            var priorDistance = simd_dot(previous, plane)
            for vertex in vertices {
                let distance = simd_dot(vertex, plane)
                if (priorDistance >= 0) != (distance >= 0) {
                    polygon.append(intersection(previous, vertex, priorDistance, distance))
                }
                if distance >= 0 { polygon.append(vertex) }
                previous = vertex
                priorDistance = distance
            }
        }
        return polygon
    }

    private static func clipSegment(_ start: SIMD4<Float>, _ end: SIMD4<Float>) -> (SIMD4<Float>, SIMD4<Float>)? {
        var a = start, b = end
        for plane in clippingPlanes {
            let da = simd_dot(a, plane), db = simd_dot(b, plane)
            if da < 0 && db < 0 { return nil }
            if da < 0 { a = intersection(a, b, da, db) }
            else if db < 0 { b = intersection(a, b, da, db) }
        }
        return (a, b)
    }

    private static func intersection(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ da: Float, _ db: Float) -> SIMD4<Float> {
        a + (b - a) * (da / (da - db))
    }
}
