import Darwin
import Foundation
import MacCadGeometry
import MacCadSketch

public struct GeometryFailure: LocalizedError, Sendable {
    public enum Kind: Sendable { case invalidInput, invalidShape, file, kernel, reference }
    public let kind: Kind
    public let message: String
    public var errorDescription: String? { message }

    init(_ status: MCGStatus) {
        switch status.code {
        case MCG_INVALID_INPUT: kind = .invalidInput
        case MCG_INVALID_SHAPE: kind = .invalidShape
        case MCG_FILE_ERROR: kind = .file
        case MCG_REFERENCE_ERROR: kind = .reference
        default: kind = .kernel
        }
        message = withUnsafeBytes(of: status.message) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

public struct SolidProperties: Sendable {
    public let solidCount: Int
    public let volume: Double
    public let minimum: SIMD3<Double>
    public let maximum: SIMD3<Double>

    init(_ value: MCGProperties) {
        solidCount = value.solidCount
        volume = value.volume
        minimum = SIMD3(value.minimum.x, value.minimum.y, value.minimum.z)
        maximum = SIMD3(value.maximum.x, value.maximum.y, value.maximum.z)
    }
}

// The handle is immutable and only the serial worker dereferences or releases it.
public final class Solid: @unchecked Sendable {
    fileprivate let pointer: OpaquePointer
    private let didRelease: (@Sendable () -> Void)?

    fileprivate init(_ pointer: OpaquePointer, didRelease: (@Sendable () -> Void)?) {
        self.pointer = pointer
        self.didRelease = didRelease
    }

    deinit {
        let address = UInt(bitPattern: pointer)
        let callback = didRelease
        GeometryService.worker.async {
            mcg_release_shape(OpaquePointer(bitPattern: address))
            callback?()
        }
    }
}

public struct DisplayMesh: Sendable {
    public struct Vertex: Sendable {
        public let position: SIMD3<Float>
        public let normal: SIMD3<Float>
    }

    public struct Edge: Sendable {
        public let key: UInt32
        public let points: Range<Int>
    }

    public let vertices: [Vertex]
    public let indices: [UInt32]
    public let faceKeys: [UInt32]
    public let edgePoints: [SIMD3<Float>]
    public let edges: [Edge]
    public let faceReferences: [UInt32: String]
    public let edgeReferences: [UInt32: String]

    fileprivate init(_ view: MCGMeshView, shape: OpaquePointer) {
        vertices = UnsafeBufferPointer(start: view.vertices, count: view.vertexCount).map {
            Vertex(position: SIMD3($0.x, $0.y, $0.z), normal: SIMD3($0.nx, $0.ny, $0.nz))
        }
        indices = Array(UnsafeBufferPointer(start: view.indices, count: view.indexCount))
        faceKeys = Array(UnsafeBufferPointer(start: view.faceKeys, count: view.indexCount / 3))
        edgePoints = UnsafeBufferPointer(start: view.edgePoints, count: view.edgePointCount).map {
            SIMD3(Float($0.x), Float($0.y), Float($0.z))
        }
        edges = UnsafeBufferPointer(start: view.edges, count: view.edgeCount).map {
            Edge(key: $0.key, points: $0.first..<($0.first + $0.count))
        }
        faceReferences = Dictionary(uniqueKeysWithValues: Set(faceKeys).compactMap { key in
            mcg_subshape_key(shape, MCG_FACE, key).map { (key, String(cString: $0)) }
        })
        edgeReferences = Dictionary(uniqueKeysWithValues: Set(edges.map(\.key)).compactMap { key in
            mcg_subshape_key(shape, MCG_EDGE, key).map { (key, String(cString: $0)) }
        })
    }
}

public struct SolidScene: Sendable {
    public let solid: Solid
    public let properties: SolidProperties
    public let mesh: DisplayMesh
}

public final class GeometryService: Sendable {
    static let worker = DispatchQueue(label: "org.maccad.geometry", qos: .userInitiated)
    private let resources: URL
    private let didRelease: (@Sendable () -> Void)?
    private let willRun: (@Sendable () -> Void)?

    public convenience init(resources: URL) {
        self.init(resources: resources, didRelease: nil)
    }

    init(resources: URL, didRelease: (@Sendable () -> Void)?, willRun: (@Sendable () -> Void)? = nil) {
        self.resources = resources
        self.didRelease = didRelease
        self.willRun = willRun
    }

    public var version: String { String(cString: mcg_version()) }

    public func box(width: Double, depth: Double, height: Double) async throws -> Solid {
        try await run {
            try self.makeSolid { mcg_make_box(width, depth, height, $0) }
        }
    }

    public func properties(of solid: Solid) async throws -> SolidProperties {
        try await run {
            var result = MCGProperties()
            try Self.check(mcg_properties(solid.pointer, &result))
            return SolidProperties(result)
        }
    }

    public func mesh(for solid: Solid, linear: Double = 0.1, angular: Double = 0.25) async throws -> DisplayMesh {
        try await run {
            var mesh: OpaquePointer?
            try Self.check(mcg_tessellate(solid.pointer, linear, angular, &mesh))
            guard let mesh else { throw GeometryFailure(.kernel, "OCCT returned no mesh.") }
            defer { mcg_release_mesh(mesh) }
            return DisplayMesh(mcg_mesh_view(mesh), shape: solid.pointer)
        }
    }

    public func scene(for solid: Solid) async throws -> SolidScene {
        let properties = try await properties(of: solid)
        let mesh = try await mesh(for: solid)
        return SolidScene(solid: solid, properties: properties, mesh: mesh)
    }

    public struct ExtrudedBody: Sendable {
        public let profileKey: String
        public let solid: Solid
    }

    public func extrude(_ draft: SketchDraft, frame: SketchFrame,
                        start: Double = 0, distance: Double) async throws -> [ExtrudedBody] {
        try await run {
            let curves = draft.entities.filter { !$0.construction }.map(\.nativeCurve)
            var group: OpaquePointer?
            try curves.withUnsafeBufferPointer {
                try Self.check(mcg_extrude($0.baseAddress, $0.count, frame.native, start, distance, &group))
            }
            guard let group else { throw GeometryFailure(.kernel, "OCCT returned no extrusion.") }
            defer { mcg_release_solids(group) }
            return try (0..<mcg_solid_count(group)).map { index in
                guard let pointer = mcg_take_solid(group, index) else {
                    throw GeometryFailure(.kernel, "OCCT returned an empty extrusion result.")
                }
                return ExtrudedBody(profileKey: String(cString: mcg_body_key(pointer)),
                                    solid: Solid(pointer, didRelease: self.didRelease))
            }
        }
    }

    public func cut(_ target: Solid, with tools: [Solid]) async throws -> Solid {
        try await run {
            let pointers: [OpaquePointer?] = tools.map { $0.pointer }
            return try withExtendedLifetime(tools) {
                try pointers.withUnsafeBufferPointer { buffer in
                    try self.makeSolid { mcg_cut(target.pointer, buffer.baseAddress, buffer.count, $0) }
                }
            }
        }
    }

    public func fillet(_ target: Solid, edges: [String], radius: Double) async throws -> Solid {
        try await run {
            let strings = edges.map { strdup($0) }
            defer { strings.forEach { free($0) } }
            guard strings.allSatisfy({ $0 != nil }) else { throw GeometryFailure(.kernel, "Could not allocate edge keys.") }
            let keys = strings.map { $0.map { UnsafePointer($0) } }
            return try keys.withUnsafeBufferPointer { buffer in
                try self.makeSolid { mcg_fillet(target.pointer, buffer.baseAddress, buffer.count, radius, $0) }
            }
        }
    }

    public func frame(of face: String, on solid: Solid, preserving previous: SketchFrame? = nil) async throws -> SketchFrame {
        try await run {
            var plane = MCGPlane()
            try face.withCString { try Self.check(mcg_face_plane(solid.pointer, $0, &plane)) }
            return try SketchFrame.planar(origin: plane.origin.vector, normal: plane.normal.vector, preserving: previous)
        }
    }

    public func encodeBRep(_ solid: Solid) async throws -> Data {
        try await run {
            var output: OpaquePointer?
            try Self.check(mcg_encode_brep(solid.pointer, &output))
            guard let output else { throw GeometryFailure(.kernel, "OCCT returned no payload.") }
            defer { mcg_release_bytes(output) }
            let view = mcg_byte_view(output)
            guard let bytes = view.data else { throw GeometryFailure(.kernel, "OCCT returned no B-rep bytes.") }
            return Data(bytes: bytes, count: view.count)
        }
    }

    public func decodeBRep(_ data: Data) async throws -> Solid {
        try await run {
            try data.withUnsafeBytes { bytes in
                try self.makeSolid { mcg_decode_brep(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, $0) }
            }
        }
    }

    public func readSTEP(_ url: URL) async throws -> Solid {
        try await run {
            let data = try Self.readBoundedSTEP(url)
            return try data.withUnsafeBytes { bytes in
                try self.makeSolid { mcg_read_step(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, $0) }
            }
        }
    }

    public func writeSTEP(_ solid: Solid, to url: URL) async throws {
        try await run {
            try withPath(url) { path in
                try Self.check(mcg_write_step(solid.pointer, path))
            }
        }
    }

    private func makeSolid(_ make: (UnsafeMutablePointer<OpaquePointer?>) -> MCGStatus) throws -> Solid {
        var pointer: OpaquePointer?
        try Self.check(make(&pointer))
        guard let pointer else { throw GeometryFailure(.kernel, "OCCT returned no solid.") }
        return Solid(pointer, didRelease: didRelease)
    }

    private func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let result: T = try await withCheckedThrowingContinuation { continuation in
            Self.worker.async {
                continuation.resume(with: Result {
                    self.willRun?()
                    try withPath(self.resources) { try Self.check(mcg_configure_resources($0)) }
                    return try body()
                })
            }
        }
        try Task.checkCancellation()
        return result
    }

    private static func check(_ status: MCGStatus) throws {
        if status.code != MCG_OK { throw GeometryFailure(status) }
    }

    private static func readBoundedSTEP(_ url: URL) throws -> Data {
        let descriptor = try withPath(url) { open($0, O_RDONLY | O_NONBLOCK) }
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size > 0, metadata.st_size <= 250 * 1024 * 1024 else {
            throw GeometryFailure(.file, "Choose a STEP file up to 250 MiB.")
        }
        let count = Int(metadata.st_size)
        guard let data = try file.read(upToCount: count + 1), data.count == count else {
            throw GeometryFailure(.file, "The STEP file changed while it was being read.")
        }
        return data
    }
}

private extension MCGPoint {
    var vector: SIMD3<Double> { SIMD3(x, y, z) }
}

private extension SketchFrame {
    var native: MCGFrame {
        MCGFrame(origin: MCGPoint(x: origin.x, y: origin.y, z: origin.z),
                 x: MCGPoint(x: xDirection.x, y: xDirection.y, z: xDirection.z),
                 y: MCGPoint(x: yDirection.x, y: yDirection.y, z: yDirection.z))
    }
}

private extension SketchEntity {
    var nativeCurve: MCGCurve {
        var result = MCGCurve()
        withUnsafeMutableBytes(of: &result.entity) { bytes in
            bytes.copyBytes(from: id.description.utf8)
        }
        switch curve {
        case .line(let a, let b):
            result.kind = MCG_LINE
            result.start = MCGPoint2(x: a.x, y: a.y)
            result.end = MCGPoint2(x: b.x, y: b.y)
        case .circle(let center, let radius):
            result.kind = MCG_CIRCLE
            result.center = MCGPoint2(x: center.x, y: center.y)
            result.radius = radius
        case .arc(let center, let radius, let start, let sweep):
            result.kind = MCG_ARC
            result.center = MCGPoint2(x: center.x, y: center.y)
            result.radius = radius
            result.startAngle = start
            result.sweep = sweep
        }
        return result
    }
}

private func withPath<T>(_ url: URL, _ body: (UnsafePointer<CChar>) throws -> T) throws -> T {
    try url.withUnsafeFileSystemRepresentation { path in
        guard let path else { throw GeometryFailure(.file, "A local file path is required.") }
        return try body(path)
    }
}
