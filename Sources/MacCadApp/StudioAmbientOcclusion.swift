import Foundation
import Metal
import os
import simd

@MainActor
final class StudioAmbientOcclusion {
    struct GeometryKey: Equatable {
        struct Body: Equatable {
            let meshID: UUID
            let offset: SIMD3<Double>
            var rotation: ViewportRenderer.BodyRotation? = nil
        }

        let bodies: [Body]
        let section: ViewportSection?
        let capID: UUID?
    }

    private struct Key: Equatable {
        let geometry: GeometryKey
        let camera: Camera
        let projection: [SIMD4<Float>]
        let width: Int
        let height: Int
    }

    struct Frame {
        fileprivate let inverseProjection: simd_float4x4
        fileprivate let radius: Float
    }

    private struct Targets {
        let normals: MTLTexture
        let depth: MTLTexture
        let occlusion: MTLTexture
    }

    private struct Cached {
        let key: Key
        let frame: Frame
        let completed: OSAllocatedUnfairLock<Bool>
    }

    private static let maximumEdge = 720
    private let device: MTLDevice
    private let normalPipeline: MTLRenderPipelineState
    private let samplePipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private var targets: Targets?
    private var cached: Cached?
    private(set) var samplePassCount = 0

    init?(device: MTLDevice) {
        guard let library = try? device.makeDefaultLibrary(bundle: .main) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, pixelFormat: MTLPixelFormat,
                      depth: Bool = false, blend: Bool = false) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            guard let vertex = library.makeFunction(name: vertex), let fragment = library.makeFunction(name: fragment) else { return nil }
            descriptor.vertexFunction = vertex; descriptor.fragmentFunction = fragment
            if depth { descriptor.depthAttachmentPixelFormat = .depth32Float }
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = pixelFormat
            if blend {
                color.isBlendingEnabled = true
                color.writeMask = [.red, .green, .blue]
                color.sourceRGBBlendFactor = .one; color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = true
        guard let normal = pipeline("viewportVertex", "studioAONormalsFragment", pixelFormat: .rgba8Unorm, depth: true),
              let sample = pipeline("blueprintContourVertex", "studioAOSampleFragment", pixelFormat: .r8Unorm),
              let composite = pipeline("blueprintContourVertex", "studioAOCompositeFragment", pixelFormat: .bgra8Unorm, blend: true),
              let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }
        self.device = device
        normalPipeline = normal; samplePipeline = sample; compositePipeline = composite
        self.depthState = depthState
    }

    static func dimensions(width: Int, height: Int) -> SIMD2<Int> {
        let size = max(1, max(width, height))
        let scale = min(0.5, Double(maximumEdge) / Double(size))
        return SIMD2(max(1, Int(Double(width) * scale)), max(1, Int(Double(height) * scale)))
    }

    func prepare(geometry: GeometryKey, camera: Camera, projection: simd_float4x4, bounds: StudioGroundShadow.Bounds,
                 width: Int, height: Int, on command: MTLCommandBuffer,
                 drawNormals: (MTLRenderCommandEncoder) -> Void) -> Frame? {
        let columns = projection.columns
        let key = Key(geometry: geometry, camera: camera, projection: [columns.0, columns.1, columns.2, columns.3],
                      width: width, height: height)
        if let cached, cached.key == key, cached.completed.withLock({ $0 }) { return cached.frame }

        guard let radius = radius(camera: camera, projection: projection, bounds: bounds),
              let targets = targets(width: width, height: height) else { return nil }
        let determinant = simd_determinant(projection)
        guard determinant.isFinite, determinant != 0 else { return nil }
        let frame = Frame(inverseProjection: simd_inverse(projection), radius: radius)
        cached = nil
        guard encodeNormals(targets, on: command, drawing: drawNormals), encodeSampling(targets, frame: frame, on: command) else { return nil }
        let completed = OSAllocatedUnfairLock(initialState: false)
        command.addCompletedHandler { command in
            let succeeded = command.status == .completed
            completed.withLock { $0 = succeeded }
        }
        cached = Cached(key: key, frame: frame, completed: completed)
        samplePassCount += 1
        return frame
    }

    private func radius(camera: Camera, projection: simd_float4x4, bounds: StudioGroundShadow.Bounds) -> Float? {
        let diagonal = simd_length(bounds.maximum - bounds.minimum)
        guard diagonal.isFinite, diagonal > 0 else { return nil }
        let direction = camera.eyeDirection
        let row = SIMD3(projection.columns.0.w, projection.columns.1.w, projection.columns.2.w)
        let inverseDistance = -simd_dot(row, direction)
        let reference: Double
        if inverseDistance > 0 {
            let center = bounds.minimum + (bounds.maximum - bounds.minimum) / 2
            reference = simd_length((camera.center - center) + SIMD3<Double>(direction) / Double(inverseDistance))
        } else {
            let vertical = SIMD3(projection.columns.0.y, projection.columns.1.y, projection.columns.2.y)
            reference = 2 / Double(simd_length(vertical))
        }
        return Float(max(0.0001, min(0.08 * diagonal, 0.07 * reference)))
    }

    private func targets(width: Int, height: Int) -> Targets? {
        let size = Self.dimensions(width: width, height: height)
        if let targets, targets.depth.width == size.x, targets.depth.height == size.y { return targets }
        cached = nil; targets = nil
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size.x, height: size.y,
                                                                   mipmapped: false)
        descriptor.storageMode = .private; descriptor.usage = [.renderTarget, .shaderRead]
        guard let normals = device.makeTexture(descriptor: descriptor) else { return nil }
        descriptor.pixelFormat = .depth32Float
        guard let depth = device.makeTexture(descriptor: descriptor) else { return nil }
        descriptor.pixelFormat = .r8Unorm
        guard let occlusion = device.makeTexture(descriptor: descriptor) else { return nil }
        let built = Targets(normals: normals, depth: depth, occlusion: occlusion)
        targets = built
        return built
    }

    private func colorPass(_ texture: MTLTexture, action: MTLLoadAction) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = texture; color.loadAction = action; color.storeAction = .store
        color.clearColor = MTLClearColorMake(0, 0, 0, 0)
        return pass
    }

    private func encodeNormals(_ targets: Targets, on command: MTLCommandBuffer,
                               drawing: (MTLRenderCommandEncoder) -> Void) -> Bool {
        let pass = colorPass(targets.normals, action: .clear)
        pass.depthAttachment.texture = targets.depth
        pass.depthAttachment.loadAction = .clear; pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(normalPipeline)
        encoder.setDepthStencilState(depthState)
        drawing(encoder)
        encoder.endEncoding()
        return true
    }

    private func encodeSampling(_ targets: Targets, frame: Frame, on command: MTLCommandBuffer) -> Bool {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: colorPass(targets.occlusion, action: .dontCare)) else { return false }
        encoder.setRenderPipelineState(samplePipeline)
        encoder.setFragmentTexture(targets.normals, index: 0)
        encoder.setFragmentTexture(targets.depth, index: 1)
        var inverse = frame.inverseProjection, radius = frame.radius
        encoder.setFragmentBytes(&inverse, length: MemoryLayout<simd_float4x4>.stride, index: 0)
        encoder.setFragmentBytes(&radius, length: MemoryLayout<Float>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    func composite(_ frame: Frame, into color: MTLTexture, solidDepth: MTLTexture, on command: MTLCommandBuffer) -> Bool {
        guard let targets, let encoder = command.makeRenderCommandEncoder(descriptor: colorPass(color, action: .load)) else { return false }
        encoder.setRenderPipelineState(compositePipeline)
        encoder.setFragmentTexture(targets.normals, index: 0)
        encoder.setFragmentTexture(targets.depth, index: 1)
        encoder.setFragmentTexture(targets.occlusion, index: 2)
        encoder.setFragmentTexture(solidDepth, index: 3)
        var inverse = frame.inverseProjection, radius = frame.radius
        encoder.setFragmentBytes(&inverse, length: MemoryLayout<simd_float4x4>.stride, index: 0)
        encoder.setFragmentBytes(&radius, length: MemoryLayout<Float>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
