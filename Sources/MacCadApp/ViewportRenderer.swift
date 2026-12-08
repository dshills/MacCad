import Foundation
import MacCadCore
import MetalKit
import simd

@MainActor
final class ViewportRenderer {
    enum Failure: LocalizedError {
        case unavailable, shaders, allocation

        var errorDescription: String? {
            switch self {
            case .unavailable: return "A Metal device and command queue are required."
            case .shaders: return "The MacCad viewport shaders could not be loaded."
            case .allocation: return "Metal could not allocate the viewport buffers."
            }
        }
    }

    struct Vertex: Sendable {
        let position: SIMD4<Float>
        let normal: SIMD4<Float>
        let color: SIMD4<Float>

        init(_ position: SIMD3<Float>, normal: SIMD3<Float> = .zero, color: SIMD3<Float>) {
            self.position = SIMD4(position, 1)
            self.normal = SIMD4(normal, 0)
            self.color = SIMD4(color, 1)
        }
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    static let background = MTLClearColorMake(0.047, 0.066, 0.094, 1)
    private let pipeline: MTLRenderPipelineState
    private let faceDepth: MTLDepthStencilState
    private let edgeDepth: MTLDepthStencilState
    private let axes: MTLBuffer
    private var vertices: MTLBuffer?
    private var indices: MTLBuffer?
    private var edges: MTLBuffer?
    private var sketchLines: MTLBuffer?
    private var indexCount = 0
    private var edgeVertexCount = 0
    private var sketchVertexCount = 0

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw Failure.unavailable
        }
        self.device = device
        self.queue = queue
        guard let library = try? device.makeDefaultLibrary(bundle: .main),
              let vertex = library.makeFunction(name: "viewportVertex"),
              let fragment = library.makeFunction(name: "viewportFragment") else {
            throw Failure.shaders
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .lessEqual
        depth.isDepthWriteEnabled = true
        guard let faceDepth = device.makeDepthStencilState(descriptor: depth) else { throw Failure.allocation }
        self.faceDepth = faceDepth
        depth.isDepthWriteEnabled = false
        guard let edgeDepth = device.makeDepthStencilState(descriptor: depth),
              let axes = Self.buffer(device, values: Self.datumAxes) else { throw Failure.allocation }
        self.edgeDepth = edgeDepth
        self.axes = axes
    }

    func setMesh(_ mesh: DisplayMesh?) throws {
        try setMeshes(mesh.map { [$0] } ?? [])
    }

    func setMeshes(_ meshes: [DisplayMesh], colors: [SIMD3<Float>?] = [], selected: Int? = nil, preview: Bool = false, increasedContrast: Bool = false) throws {
        guard !meshes.isEmpty else {
            vertices = nil
            indices = nil
            edges = nil
            indexCount = 0
            edgeVertexCount = 0
            return
        }
        let faceColor = preview ? SIMD3<Float>(0.89, 0.67, 0.36) : SIMD3<Float>(0.41, 0.76, 0.85)
        var surface: [Vertex] = []
        var triangles: [UInt32] = []
        let edgeColor = SIMD3<Float>(0.07, 0.17, 0.22)
        var wire: [Vertex] = []
        for (index, mesh) in meshes.enumerated() {
            let color = preview || !colors.indices.contains(index) ? faceColor : colors[index] ?? faceColor
            let outline: SIMD3<Float>
            if increasedContrast {
                outline = selected == index ? SIMD3(repeating: 1) : SIMD3(repeating: 0.015)
            } else {
                outline = !preview && selected == index ? SIMD3(1, 0.78, 0.35) : edgeColor
            }
            guard surface.count <= Int(UInt32.max) - mesh.vertices.count else { throw Failure.allocation }
            let offset = UInt32(surface.count)
            surface += mesh.vertices.map { Vertex($0.position, normal: $0.normal, color: color) }
            triangles += mesh.indices.map { $0 + offset }
            for edge in mesh.edges where edge.points.count >= 2 {
                for index in edge.points.dropLast() {
                    wire.append(Vertex(mesh.edgePoints[index], color: outline))
                    wire.append(Vertex(mesh.edgePoints[index + 1], color: outline))
                }
            }
        }
        guard let vertexBuffer = Self.buffer(device, values: surface),
              let indexBuffer = Self.buffer(device, values: triangles) else { throw Failure.allocation }
        let edgeBuffer = Self.buffer(device, values: wire)
        if !wire.isEmpty && edgeBuffer == nil { throw Failure.allocation }
        vertices = vertexBuffer
        indices = indexBuffer
        edges = edgeBuffer
        indexCount = triangles.count
        edgeVertexCount = wire.count
    }

    func setOrbitFixture(_ fixture: OrbitFixture) throws {
        guard let vertices = Self.buffer(device, values: fixture.vertices),
              let indices = Self.buffer(device, values: fixture.indices) else { throw Failure.allocation }
        self.vertices = vertices
        self.indices = indices
        indexCount = fixture.indices.count
        edges = nil
        edgeVertexCount = 0
    }

    func setSketchLines(_ lines: [SIMD3<Float>]) throws {
        let color = SIMD3<Float>(0.49, 0.83, 0.95)
        let buffer = Self.buffer(device, values: lines.map { Vertex($0, color: color) })
        if !lines.isEmpty, buffer == nil { throw Failure.allocation }
        sketchLines = buffer
        sketchVertexCount = lines.count
    }

    func encode(on command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, camera: Camera, aspect: Float) -> Bool {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var transform = camera.matrix(aspect: aspect)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        encoder.setDepthStencilState(faceDepth)
        if let vertices, let indices {
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32,
                                          indexBuffer: indices, indexBufferOffset: 0)
            if let edges {
                encoder.setDepthStencilState(edgeDepth)
                encoder.setDepthBias(-0.00008, slopeScale: 0, clamp: 0)
                encoder.setVertexBuffer(edges, offset: 0, index: 0)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: edgeVertexCount)
            }
        } else {
            encoder.setVertexBuffer(axes, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: Self.datumAxes.count)
        }
        if let sketchLines {
            encoder.setDepthStencilState(edgeDepth)
            encoder.setDepthBias(-0.00008, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(sketchLines, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: sketchVertexCount)
        }
        encoder.endEncoding()
        return true
    }

    private static func buffer<T>(_ device: MTLDevice, values: [T]) -> MTLBuffer? {
        values.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress, !bytes.isEmpty else { return nil }
            return device.makeBuffer(bytes: start, length: bytes.count, options: .storageModeShared)
        }
    }

    private static let datumAxes: [Vertex] = [
        Vertex(.zero, color: SIMD3(0.90, 0.33, 0.34)), Vertex(SIMD3(18, 0, 0), color: SIMD3(0.90, 0.33, 0.34)),
        Vertex(.zero, color: SIMD3(0.31, 0.75, 0.47)), Vertex(SIMD3(0, 18, 0), color: SIMD3(0.31, 0.75, 0.47)),
        Vertex(.zero, color: SIMD3(0.34, 0.62, 0.98)), Vertex(SIMD3(0, 0, 18), color: SIMD3(0.34, 0.62, 0.98))
    ]
}
