import simd

/// A bounds hierarchy for a display mesh, built with tessellation off the UI thread.
public struct MeshPickIndex: Sendable {
    public struct Bounds: Sendable {
        private var minimum = SIMD3<Double>(repeating: .greatestFiniteMagnitude)
        private var maximum = SIMD3<Double>(repeating: -.greatestFiniteMagnitude)

        fileprivate var isEmpty: Bool { minimum.x > maximum.x }
        fileprivate var center: SIMD3<Double> { (minimum + maximum) / 2 }

        fileprivate mutating func include(_ point: SIMD3<Double>) {
            minimum = simd_min(minimum, point)
            maximum = simd_max(maximum, point)
        }

        fileprivate mutating func include(_ bounds: Bounds) {
            minimum = simd_min(minimum, bounds.minimum)
            maximum = simd_max(maximum, bounds.maximum)
        }

        /// Each half-space is expressed in mesh-local coordinates. Test the
        /// corner furthest inside each plane and allow for rounding error.
        public func intersects(_ planes: [SIMD4<Double>]) -> Bool {
            guard !isEmpty else { return false }
            for plane in planes {
                let extreme = SIMD4(plane.x >= 0 ? maximum.x : minimum.x,
                                    plane.y >= 0 ? maximum.y : minimum.y,
                                    plane.z >= 0 ? maximum.z : minimum.z, 1)
                let terms = plane * extreme
                let tolerance = 16 * Double.ulpOfOne * simd_reduce_add(simd_abs(terms))
                if simd_reduce_add(terms) < -tolerance { return false }
            }
            return true
        }

        fileprivate func gridScale() -> SIMD3<Double> {
            1023 / simd_max(maximum - minimum, SIMD3(repeating: 1e-6))
        }

        fileprivate func gridPosition(of point: SIMD3<Double>, scale: SIMD3<Double>) -> SIMD3<UInt32> {
            let relative = (point - minimum) * scale
            let cell = simd_clamp(relative, SIMD3<Double>.zero, SIMD3<Double>(repeating: 1023))
            return SIMD3(UInt32(cell.x), UInt32(cell.y), UInt32(cell.z))
        }
    }

    public struct Primitives: Sendable {
        private indirect enum Node: Sendable {
            case leaf(Bounds, Range<Int>)
            case branch(Bounds, Node, Node)

            var bounds: Bounds {
                switch self {
                case .leaf(let bounds, _), .branch(let bounds, _, _): bounds
                }
            }
        }

        private struct Member {
            let ordinal: Int
            let bounds: Bounds
            let key: UInt32
        }

        private static let leafSize = 32
        private let root: Node
        private let order: [Int]
        fileprivate var bounds: Bounds { root.bounds }

        fileprivate init(count: Int, extent: (Int, inout Bounds) -> Void) {
            if count <= Self.leafSize {
                var box = Bounds()
                for index in 0..<count { extent(index, &box) }
                root = .leaf(box, 0..<count)
                order = []
                return
            }

            var total = Bounds()
            let primitiveBounds = (0..<count).map { index in
                var box = Bounds()
                extent(index, &box)
                total.include(box)
                return box
            }
            let scale = total.gridScale()
            var members: [Member] = []
            members.reserveCapacity(count)
            for (index, box) in primitiveBounds.enumerated() {
                let cell = total.gridPosition(of: box.center, scale: scale)
                members.append(Member(ordinal: index, bounds: box, key: Self.mortonCode(cell)))
            }
            members.sort { a, b in
                a.key == b.key ? a.ordinal < b.ordinal : a.key < b.key
            }
            order = members.map(\.ordinal)
            root = Self.hierarchy(members, in: 0..<count)
        }

        private static func hierarchy(_ members: [Member], in range: Range<Int>) -> Node {
            if range.count <= leafSize {
                var bounds = Bounds()
                for index in range { bounds.include(members[index].bounds) }
                return .leaf(bounds, range)
            }
            let middle = range.lowerBound + range.count / 2
            let left = hierarchy(members, in: range.lowerBound..<middle)
            let right = hierarchy(members, in: middle..<range.upperBound)
            var bounds = left.bounds
            bounds.include(right.bounds)
            return .branch(bounds, left, right)
        }

        private static func mortonCode(_ position: SIMD3<UInt32>) -> UInt32 {
            // Spread the ten bits of each coordinate into every third bit
            // so adjacent cells are usually close in the resulting order.
            func spread(_ coordinate: UInt32) -> UInt32 {
                let a = (coordinate | (coordinate << 16)) & 0x030000FF
                let b = (a | (a << 8)) & 0x0300F00F
                let c = (b | (b << 4)) & 0x030C30C3
                return (c | (c << 2)) & 0x09249249
            }
            return spread(position.x) | (spread(position.y) << 1) | (spread(position.z) << 2)
        }

        public func forEach(overlapping planes: [SIMD4<Double>], _ visit: (Int) -> Void) {
            func search(_ node: Node) {
                guard node.bounds.intersects(planes) else { return }
                switch node {
                case .leaf(_, let range):
                    if order.isEmpty {
                        for index in range { visit(index) }
                    } else {
                        for index in range { visit(order[index]) }
                    }
                case .branch(_, let left, let right):
                    search(left)
                    search(right)
                }
            }
            search(root)
        }
    }

    public let bounds: Bounds
    public let triangles: Primitives
    public let edges: Primitives
    public let vertices: Primitives

    init(faces: [DisplayMesh.Vertex], indices: [UInt32], edges: [DisplayMesh.Edge], edgePoints: [SIMD3<Double>],
         corners: [SIMD3<Double>]) {
        triangles = Primitives(count: indices.count / 3) { index, bounds in
            let offset = index * 3
            bounds.include(faces[Int(indices[offset])].position)
            bounds.include(faces[Int(indices[offset + 1])].position)
            bounds.include(faces[Int(indices[offset + 2])].position)
        }
        self.edges = Primitives(count: edges.count) { index, bounds in
            for point in edges[index].points { bounds.include(edgePoints[point]) }
        }
        vertices = Primitives(count: corners.count) { index, bounds in
            bounds.include(corners[index])
        }
        var total = triangles.bounds
        total.include(self.edges.bounds)
        total.include(vertices.bounds)
        bounds = total
    }
}
