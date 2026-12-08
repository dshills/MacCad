import Darwin
import Foundation
import MacCadGeometry

public struct GeometryFailure: LocalizedError, Sendable {
    public enum Kind: Sendable { case invalidInput, invalidShape, file, kernel }
    public let kind: Kind
    public let message: String
    public var errorDescription: String? { message }

    init(_ status: MCGStatus) {
        switch status.code {
        case MCG_INVALID_INPUT: kind = .invalidInput
        case MCG_INVALID_SHAPE: kind = .invalidShape
        case MCG_FILE_ERROR: kind = .file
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

    fileprivate init(_ view: MCGMeshView) {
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
            return DisplayMesh(mcg_mesh_view(mesh))
        }
    }

    public func scene(for solid: Solid) async throws -> SolidScene {
        let properties = try await properties(of: solid)
        let mesh = try await mesh(for: solid)
        return SolidScene(solid: solid, properties: properties, mesh: mesh)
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

private func withPath<T>(_ url: URL, _ body: (UnsafePointer<CChar>) throws -> T) throws -> T {
    try url.withUnsafeFileSystemRepresentation { path in
        guard let path else { throw GeometryFailure(.file, "A local file path is required.") }
        return try body(path)
    }
}
