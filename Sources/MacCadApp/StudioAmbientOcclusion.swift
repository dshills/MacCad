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

    private struct Targets { let normals, depth, occlusion: MTLTexture }
    private struct Cached { let key: Key; let frame: Frame; let completed: OSAllocatedUnfairLock<Bool> }

    private static let maximumEdge = 720
    private let device: MTLDevice
    private let normalPipeline, samplePipeline, compositePipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private var targets: Targets?
    private var cached: Cached?
    private(set) var samplePassCount = 0

    init?(_ programs: ViewportPrograms) {
        let device = programs.device
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual; depthDescriptor.isDepthWriteEnabled = true
        guard let normal = try? programs.render("viewportVertex", "studioAONormalsFragment", format: .rgba8Unorm, depth: true),
              let sample = try? programs.render("blueprintContourVertex", "studioAOSampleFragment", format: .r8Unorm),
              let composite = try? programs.render("blueprintContourVertex", "studioAOCompositeFragment", blend: .occlusion),
              let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }
        self.device = device; self.depthState = depthState
        normalPipeline = normal; samplePipeline = sample; compositePipeline = composite
    }

    static func dimensions(width: Int, height: Int) -> SIMD2<Int> {
        let scale = min(0.5, Double(maximumEdge) / Double(max(1, max(width, height))))
        return SIMD2(max(1, Int(Double(width) * scale)), max(1, Int(Double(height) * scale)))
    }

    func prepare(geometry: GeometryKey, camera: Camera, projection: simd_float4x4, bounds: StudioGroundShadow.Bounds,
                 width: Int, height: Int, on command: MTLCommandBuffer,
                 drawNormals: (MTLRenderCommandEncoder) -> Void) -> Frame? {
        let c = projection.columns
        let key = Key(geometry: geometry, camera: camera, projection: [c.0, c.1, c.2, c.3], width: width, height: height)
        if let cached, cached.key == key, cached.completed.withLock({ $0 }) { return cached.frame }
        guard let radius = radius(camera: camera, projection: projection, bounds: bounds),
              let targets = targets(width: width, height: height) else { return nil }
        let determinant = simd_determinant(projection)
        guard determinant.isFinite, determinant != 0 else { return nil }
        let frame = Frame(inverseProjection: simd_inverse(projection), radius: radius)
        cached = nil
        guard encodeNormals(targets, on: command, drawing: drawNormals),
              command.drawScreen(samplePipeline, into: targets.occlusion, bind: { bind(targets, frame, to: $0) }) else { return nil }
        let completed = OSAllocatedUnfairLock(initialState: false)
        command.addCompletedHandler { cmd in
            let succeeded = cmd.status == .completed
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
        let inverseDistance = -simd_dot(SIMD3(projection.columns.0.w, projection.columns.1.w, projection.columns.2.w), direction)
        let reference: Double = if inverseDistance > 0 {
            simd_length((camera.center - (bounds.minimum + bounds.maximum) / 2) + SIMD3<Double>(direction) / Double(inverseDistance))
        } else {
            2 / Double(simd_length(SIMD3(projection.columns.0.y, projection.columns.1.y, projection.columns.2.y)))
        }
        return Float(max(0.0001, min(0.08 * diagonal, 0.07 * reference)))
    }

    private func targets(width: Int, height: Int) -> Targets? {
        let size = Self.dimensions(width: width, height: height)
        if let targets, targets.depth.width == size.x, targets.depth.height == size.y { return targets }
        cached = nil; targets = nil
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size.x, height: size.y, mipmapped: false)
        d.storageMode = .private; d.usage = [.renderTarget, .shaderRead]
        guard let normals = device.makeTexture(descriptor: d) else { return nil }
        d.pixelFormat = .depth32Float; guard let depth = device.makeTexture(descriptor: d) else { return nil }
        d.pixelFormat = .r8Unorm; guard let occlusion = device.makeTexture(descriptor: d) else { return nil }
        let built = Targets(normals: normals, depth: depth, occlusion: occlusion)
        targets = built
        return built
    }

    private func encodeNormals(_ targets: Targets, on command: MTLCommandBuffer,
                               drawing: (MTLRenderCommandEncoder) -> Void) -> Bool {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = targets.normals; color.loadAction = .clear; color.storeAction = .store
        color.clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.depthAttachment.texture = targets.depth; pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store; pass.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(normalPipeline)
        encoder.setDepthStencilState(depthState)
        drawing(encoder)
        encoder.endEncoding()
        return true
    }

    private func bind(_ targets: Targets, _ frame: Frame, to encoder: MTLRenderCommandEncoder) {
        encoder.setFragmentTexture(targets.normals, index: 0)
        encoder.setFragmentTexture(targets.depth, index: 1)
        encoder.fragmentValue(frame.inverseProjection, at: 0)
        encoder.fragmentValue(frame.radius, at: 1)
    }

    func composite(_ frame: Frame, into color: MTLTexture, solidDepth: MTLTexture, on command: MTLCommandBuffer) -> Bool {
        guard let targets else { return false }
        return command.drawScreen(compositePipeline, into: color, load: .load) { encoder in
            bind(targets, frame, to: encoder)
            encoder.setFragmentTexture(targets.occlusion, index: 2)
            encoder.setFragmentTexture(solidDepth, index: 3)
        }
    }
}
