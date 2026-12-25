import simd

/// A bounds hierarchy for a display mesh, built on first use. The viewport prepares visible meshes off the UI thread.
public struct MeshPickIndex: Sendable {
    public struct Bounds: Sendable {
        private var minimum = SIMD3<Double>(repeating: .greatestFiniteMagnitude)
        private var maximum = SIMD3<Double>(repeating: -.greatestFiniteMagnitude)

        fileprivate var isEmpty: Bool { minimum.x > maximum.x }
        fileprivate var center: SIMD3<Double> { (minimum + maximum) / 2 }
        fileprivate mutating func include(_ point: SIMD3<Double>) { minimum = simd_min(minimum, point); maximum = simd_max(maximum, point) }
        fileprivate mutating func include(_ bounds: Bounds) { minimum = simd_min(minimum, bounds.minimum); maximum = simd_max(maximum, bounds.maximum) }

        /// Each half-space is expressed in mesh-local coordinates. Test the
        /// corner furthest inside each plane and allow for rounding error.
        public func intersects(_ planes: [SIMD4<Double>]) -> Bool {
            guard !isEmpty else { return false }
            for plane in planes {
                let extreme = SIMD4(plane.x >= 0 ? maximum.x : minimum.x,
                                    plane.y >= 0 ? maximum.y : minimum.y,
                                    plane.z >= 0 ? maximum.z : minimum.z, 1)
                let terms = plane * extreme
                if simd_reduce_add(terms) < -16 * Double.ulpOfOne * simd_reduce_add(simd_abs(terms)) { return false }
            }
            return true
        }

        fileprivate func gridScale() -> SIMD3<Double> { 1023 / simd_max(maximum - minimum, SIMD3(repeating: 1e-6)) }

        fileprivate func gridPosition(of point: SIMD3<Double>, scale: SIMD3<Double>) -> SIMD3<UInt32> {
            let cell = simd_clamp((point - minimum) * scale, .zero, SIMD3(repeating: 1023))
            return SIMD3(UInt32(cell.x), UInt32(cell.y), UInt32(cell.z))
        }
    }

    public struct Primitives: Sendable {
        private struct Node: Sendable {
            let bounds: Bounds
            /// Leaf: start index in `order` (or raw index when `order` is empty). Branch: right child index (left is `index + 1`).
            let first: Int
            /// Leaf primitive count (> 0), or 0 for an internal branch node.
            let count: Int
        }

        private struct Member { let ordinal: Int; let bounds: Bounds; var key: UInt32 }

        private static let leafSize = 32
        static let empty = Primitives(nodes: [], order: [], bounds: Bounds())
        private let nodes: [Node]
        private let order: [Int]
        fileprivate var storageBytes: Int {
            nodes.count * MemoryLayout<Node>.stride + order.count * MemoryLayout<Int>.stride
        }
        fileprivate let bounds: Bounds

        private init(nodes: [Node], order: [Int], bounds: Bounds) {
            self.nodes = nodes; self.order = order; self.bounds = bounds
        }

        fileprivate init(count: Int, extent: (Int, inout Bounds) -> Void) {
            guard count > 0 else { self.init(nodes: [], order: [], bounds: Bounds()); return }
            if count <= Self.leafSize {
                var box = Bounds()
                for index in 0..<count { extent(index, &box) }
                self.init(nodes: [Node(bounds: box, first: 0, count: count)], order: [], bounds: box)
                return
            }

            var total = Bounds()
            var members: [Member] = []
            members.reserveCapacity(count)
            for index in 0..<count {
                var box = Bounds()
                extent(index, &box)
                total.include(box)
                members.append(Member(ordinal: index, bounds: box, key: 0))
            }
            let scale = total.gridScale()
            for index in members.indices {
                members[index].key = Self.mortonCode(total.gridPosition(of: members[index].bounds.center, scale: scale))
            }
            members.sort { $0.key == $1.key ? $0.ordinal < $1.ordinal : $0.key < $1.key }

            var built: [Node] = []
            built.reserveCapacity(max(1, (count / Self.leafSize) * 4))
            func build(_ range: Range<Int>) -> Bounds {
                let slot = built.count
                if range.count <= Self.leafSize {
                    var box = Bounds()
                    for index in range { box.include(members[index].bounds) }
                    built.append(Node(bounds: box, first: range.lowerBound, count: range.count))
                    return box
                }
                built.append(Node(bounds: Bounds(), first: 0, count: 0))
                let middle = range.lowerBound + range.count / 2
                var box = build(range.lowerBound..<middle)
                let right = built.count
                box.include(build(middle..<range.upperBound))
                built[slot] = Node(bounds: box, first: right, count: 0)
                return box
            }
            let rootBounds = build(0..<count)
            self.init(nodes: built, order: members.map(\.ordinal), bounds: rootBounds)
        }

        private static func mortonCode(_ p: SIMD3<UInt32>) -> UInt32 {
            // Spread ten bits per axis into every third bit to preserve spatial locality.
            func spread(_ c: UInt32) -> UInt32 {
                let a = (c | (c << 16)) & 0x030000FF
                let b = (a | (a << 8)) & 0x0300F00F
                let d = (b | (b << 4)) & 0x030C30C3
                return (d | (d << 2)) & 0x09249249
            }
            return spread(p.x) | (spread(p.y) << 1) | (spread(p.z) << 2)
        }

        public func forEach(overlapping planes: [SIMD4<Double>], _ visit: (Int) -> Void) {
            guard !nodes.isEmpty else { return }
            var stack = [0]
            stack.reserveCapacity(32)
            while let index = stack.popLast() {
                let node = nodes[index]
                guard node.bounds.intersects(planes) else { continue }
                if node.count > 0 {
                    let range = node.first..<(node.first + node.count)
                    if order.isEmpty { for i in range { visit(i) } } else { for i in range { visit(order[i]) } }
                } else {
                    stack.append(node.first)
                    stack.append(index + 1)
                }
            }
        }
    }

    static let empty = MeshPickIndex(bounds: Bounds(), triangles: .empty, edges: .empty, vertices: .empty)
    public let bounds: Bounds
    public let triangles: Primitives
    public let edges: Primitives
    public let vertices: Primitives
    var storageBytes: Int { triangles.storageBytes + edges.storageBytes + vertices.storageBytes }

    private init(bounds: Bounds, triangles: Primitives, edges: Primitives, vertices: Primitives) {
        self.bounds = bounds; self.triangles = triangles; self.edges = edges; self.vertices = vertices
    }

    static func bounds(faces: [DisplayMesh.Vertex], indices: [UInt32], edges: [DisplayMesh.Edge], edgePoints: [SIMD3<Double>],
                       edgeDisplayIndices: [UInt32], corners: [SIMD3<Double>]) -> Bounds {
        var total = Bounds()
        for index in indices.prefix(indices.count / 3 * 3) { total.include(faces[Int(index)].position) }
        for edge in edges {
            for point in edge.points { total.include(edgePoints[point]) }
            for vertex in edgeDisplayIndices[edge.displayIndices] { total.include(faces[Int(vertex)].position) }
        }
        for corner in corners { total.include(corner) }
        return total
    }

    init(faces: [DisplayMesh.Vertex], indices: [UInt32], edges: [DisplayMesh.Edge], edgePoints: [SIMD3<Double>],
         edgeDisplayIndices: [UInt32], corners: [SIMD3<Double>]) {
        triangles = Primitives(count: indices.count / 3) { index, bounds in
            let offset = index * 3
            bounds.include(faces[Int(indices[offset])].position)
            bounds.include(faces[Int(indices[offset + 1])].position)
            bounds.include(faces[Int(indices[offset + 2])].position)
        }
        self.edges = Primitives(count: edges.count) { index, bounds in
            let edge = edges[index]
            for point in edge.points { bounds.include(edgePoints[point]) }
            // The analytic samples and the polygon on triangulation can have different extrema.
            for vertex in edgeDisplayIndices[edge.displayIndices] { bounds.include(faces[Int(vertex)].position) }
        }
        vertices = Primitives(count: corners.count) { index, bounds in bounds.include(corners[index]) }
        var total = triangles.bounds
        total.include(self.edges.bounds)
        total.include(vertices.bounds)
        bounds = total
    }
}
