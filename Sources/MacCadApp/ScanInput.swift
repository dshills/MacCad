import Foundation
@_spi(Spatial) import MacCadSketch
import simd

/// Reference coordinates are in millimeters. Faces index the shared vertex buffer.
/// A point scan has no faces. Never invent connectivity across holes in a scan.
struct ScanCloud: Equatable, Codable, Sendable {
    typealias Point = SIMD3<Double>
    typealias Face = SIMD3<Int>
    var points: [Point]
    var triangles: [Face]

    static let pointLimit = 300_000, triangleLimit = 500_000
    static let sizeError = MCPFailure("Use at most 300,000 points and 500,000 triangles. Reduce the scan before merging.")
    private static let fileError = MCPFailure("Select a regular STL, OBJ, PLY or XYZ scan file up to 32 MB.")

    init(points: [Point], triangles: [Face]) {
        self.points = points
        self.triangles = triangles
    }

    private enum CodingKeys: CodingKey { case points, triangles }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, limit: Int) throws -> [T] {
            var stream = try container.nestedUnkeyedContainer(forKey: key)
            guard (stream.count ?? 0) <= limit else { throw Self.sizeError }
            var result = [T]()
            result.reserveCapacity(stream.count ?? 0)
            while !stream.isAtEnd {
                guard result.count < limit else { throw Self.sizeError }
                result.append(try stream.decode(T.self))
            }
            return result
        }
        points = try read(.points, limit: Self.pointLimit)
        triangles = try read(.triangles, limit: Self.triangleLimit)
        _ = try validated()
    }

    static func load(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw fileError }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize,
              (1...32_000_000).contains(size) else { throw fileError }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: size + 1), data.count == size else {
            throw MCPFailure("The scan changed while reading. Load it again.")
        }
        return try read(data, format: url.pathExtension)
    }

    static func read(_ data: Data, format: String) throws -> Self {
        guard (1...32_000_000).contains(data.count) else { throw fileError }
        let cloud: Self
        switch format.lowercased() {
        case "stl":
            let mesh = try MeshReference(data: data, scale: 1)
            cloud = Self(points: mesh.points, triangles: mesh.triangles)
        case "ply": cloud = try readPLY(data)
        case "xyz": cloud = try readLines(data, obj: false)
        case "obj": cloud = try readLines(data, obj: true)
        default: throw fileError
        }
        return try cloud.validated()
    }

    private static func inBounds(_ p: Point) -> Bool {
        abs(p.x) <= 1e7 && abs(p.y) <= 1e7 && abs(p.z) <= 1e7
    }

    func validated() throws -> Self {
        guard !points.isEmpty else { throw MCPFailure("No scan points remain. Check the input and noise filter.") }
        guard points.count <= Self.pointLimit, triangles.count <= Self.triangleLimit else { throw Self.sizeError }
        guard points.allSatisfy(Self.inBounds) else { throw MCPFailure("Check scan coordinates and scale. Use finite coordinates within ±10,000,000 mm.") }
        for (i, t) in triangles.enumerated() {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard t.min() >= 0, t.max() < points.count,
                  simd_length_squared(simd_cross(points[t.y] - points[t.x], points[t.z] - points[t.x])) > 0 else {
                throw MCPFailure("Invalid index or collapsed triangle at scan facet \(i + 1).")
            }
        }
        return self
    }

    /// Radius filtering runs in scaled space before voxel centroids. Preserve first-seen
    /// voxel order so that repeat imports and landmark selection are deterministic.
    func processed(scale: Double = 1, voxelMM: Double = 0, noiseRadiusMM: Double = 0, minNeighbors: Int = 2) throws -> Self {
        guard scale.isFinite, scale > 0,
              [voxelMM, noiseRadiusMM].allSatisfy({ $0 == 0 || (1e-6...1e7).contains($0) }),
              (1...128).contains(minNeighbors) else {
            throw MCPFailure("Use a positive scale, a voxel and radius of 0 (off) or 0.000001…10,000,000 mm and 1…128 neighbors.")
        }
        _ = try validated()
        let scaled = scale == 1 ? self : try Self(points: points.map { $0 * scale }, triangles: triangles).validated()
        guard voxelMM > 0 || noiseRadiusMM > 0 else { return scaled }
        func bin(_ p: Point, _ width: Double) -> Face {
            Face(Int(floor(p.x / width)), Int(floor(p.y / width)), Int(floor(p.z / width)))
        }
        var keep = [Bool](repeating: true, count: points.count)
        if noiseRadiusMM > 0 {
            var bins = [Face: [Int]]()
            for (i, p) in scaled.points.enumerated() { bins[bin(p, noiseRadiusMM), default: []].append(i) }
            var offsets: [Face] = [.zero]
            for x in -1...1 { for y in -1...1 { for z in -1...1 where x != 0 || y != 0 || z != 0 {
                offsets.append(Face(x, y, z))
            } } }
            var budget = 50_000_000
            next: for (i, p) in scaled.points.enumerated() {
                if i.isMultiple(of: 512) { try Task.checkCancellation() }
                let origin = bin(p, noiseRadiusMM)
                var found = 0
                for delta in offsets {
                    guard let group = bins[origin &+ delta] else { continue }
                    for j in group where i != j {
                        budget -= 1
                        guard budget >= 0 else { throw MCPFailure("Too many nearby points. Downsample before filtering or reduce the search radius.") }
                        if simd_distance_squared(p, scaled.points[j]) <= noiseRadiusMM * noiseRadiusMM {
                            found += 1
                            if found >= minNeighbors { continue next }
                        }
                    }
                }
                keep[i] = false
            }
        }
        var output = [Point](), counts = [Int](), ids = [Face: Int]()
        var mapping = [Int](repeating: -1, count: points.count)
        for (i, p) in scaled.points.enumerated() where keep[i] {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let key = voxelMM > 0 ? bin(p, voxelMM) : .zero
            if voxelMM > 0, let index = ids[key] {
                mapping[i] = index
                counts[index] += 1
                output[index] += (p - output[index]) / Double(counts[index])
            } else {
                if voxelMM > 0 { ids[key] = output.count; counts.append(1) }
                mapping[i] = output.count
                output.append(p)
            }
        }
        let faces = triangles.compactMap { f -> Face? in
            let a = mapping[f.x], b = mapping[f.y], c = mapping[f.z]
            guard a >= 0, b >= 0, c >= 0,
                  simd_length_squared(simd_cross(output[b] - output[a], output[c] - output[a])) > 0 else { return nil }
            return Face(a, b, c)
        }
        return try Self(points: output, triangles: faces).validated()
    }

    /// Kabsch registration from moving landmarks to stationary ones. The final
    /// singular direction absorbs any reflection, keeping the result a rigid motion.
    func merged(with moving: Self, source: [Point], target: [Point]) throws -> (cloud: Self, rmsMM: Double) {
        _ = try validated()
        _ = try moving.validated()
        guard points.count + moving.points.count <= Self.pointLimit,
              triangles.count + moving.triangles.count <= Self.triangleLimit else { throw Self.sizeError }
        guard (3...256).contains(source.count), source.count == target.count,
              source.allSatisfy(Self.inBounds), target.allSatisfy(Self.inBounds) else {
            throw MCPFailure("Match 3…256 pairs of landmarks on the new and existing scans in millimeters.")
        }
        let count = Double(source.count)
        let a = source.reduce(Point.zero, +) / count, b = target.reduce(Point.zero, +) / count
        var covariance = [Double](repeating: 0, count: 9)
        for (p, q) in zip(source, target) {
            for i in 0..<3 { for j in 0..<3 {
                covariance[i + 3 * j] += (p[i] - a[i]) * (q[j] - b[j])
            } }
        }
        guard let svd = SketchFactorization(rows: 3, columns: 3, matrix: covariance),
              svd.singular[1] > max(1e-14, svd.singular[0] * 1e-10) else {
            throw MCPFailure("Choose well-spaced matching landmarks that do not lie on one line.")
        }
        func matrix(_ values: [Double]) -> simd_double3x3 {
            simd_double3x3(Point(values[0], values[1], values[2]), Point(values[3], values[4], values[5]),
                           Point(values[6], values[7], values[8]))
        }
        let uT = matrix(svd.left).transpose
        var v = matrix(svd.right).transpose
        if simd_determinant(v * uT) < 0 { v.columns.2 = -v.columns.2 }
        let rotation = v * uT
        func move(_ p: Point) -> Point { rotation * (p - a) + b }
        var squared = 0.0
        for (p, q) in zip(source, target) { squared += simd_distance_squared(move(p), q) }
        let faces = moving.triangles.map { $0 &+ Face(repeating: points.count) }
        let result = Self(points: points + moving.points.map(move), triangles: triangles + faces)
        return (try result.validated(), sqrt(squared / count))
    }
}
