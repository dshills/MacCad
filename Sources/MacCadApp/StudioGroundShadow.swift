import Foundation
import Metal
import os
import simd

/// A world-space shadow mask. Orbiting changes the receiver projection and leaves the mask cached.
@MainActor
final class StudioGroundShadow {
    struct Bounds {
        let minimum: SIMD3<Double>
        let maximum: SIMD3<Double>

        func translated(by offset: SIMD3<Double>) -> Self { .init(minimum: minimum + offset, maximum: maximum + offset) }

        func canCast(in section: ViewportSection?) -> Bool {
            guard let section else { return true }
            let d = -section.cutSide
            let furthest = SIMD3(d.x >= 0 ? maximum.x : minimum.x, d.y >= 0 ? maximum.y : minimum.y, d.z >= 0 ? maximum.z : minimum.z)
            return section.retains(furthest, relativeTo: .zero)
        }
    }

    struct Caster {
        let id: UUID
        let vertices: MTLBuffer
        let indices: MTLBuffer?
        let count: Int
        let origins: [SIMD3<Double>]
        let offset: SIMD3<Double>
        /// Only solids contribute bounds. Section caps inherit the solids' footprint.
        let bounds: Bounds?
        var rotation: ViewportRenderer.BodyRotation? = nil
    }

    struct Receiver {
        let center: SIMD3<Double>
        let size: SIMD2<Double>

        fileprivate func facesCamera(_ camera: Camera, projection: simd_float4x4) -> Bool {
            let direction = camera.eyeDirection
            let w = SIMD3(projection.columns.0.w, projection.columns.1.w, projection.columns.2.w)
            // Works during perspective transitions and when the camera is above the world plane looking upward.
            return Double(direction.z) + (camera.center.z - center.z) * Double(-simd_dot(w, direction)) > 1e-6
        }
    }

    private struct Key: Equatable {
        struct Part: Equatable {
            let meshID: UUID
            let offset: SIMD3<Double>
            let rotation: ViewportRenderer.BodyRotation?
        }
        let parts: [Part]
        let section: ViewportSection?
        let direction: SIMD2<Double>
    }

    private struct Cached {
        let key: Key
        let receiver: Receiver
        let completed: OSAllocatedUnfairLock<Bool>
    }

    private static let maskSize = 384

    // Approximate the rig with one area light weighted by filtered energy reaching a horizontal floor.
    private func shadowDirection(_ lighting: StudioSettings.Lighting) -> SIMD2<Double> {
        func contribution(_ light: SIMD4<Float>, _ tint: SIMD4<Float>) -> SIMD3<Float> {
            SIMD3(light.x, light.y, light.z) * (simd_dot(tint, SIMD4(0.2126, 0.7152, 0.0722, 0)) * max(0, light.z))
        }
        let sum = contribution(lighting.keyDirection, lighting.keyTint)
                + contribution(lighting.fillDirection, lighting.fillTint)
                + contribution(lighting.rimDirection, lighting.rimTint)
        return -SIMD2<Double>(SIMD2(sum.x, sum.y)) / Double(sum.z + lighting.ambient)
    }

    private let device: MTLDevice
    private let pipeline: MTLRenderPipelineState
    private let blurPipeline: MTLRenderPipelineState
    private let groundPipeline: MTLRenderPipelineState
    let multisampledReceiver: MTLRenderPipelineState?
    private let depth: MTLDepthStencilState
    private let mask: MTLTexture
    private let blur: MTLTexture
    private var cached: Cached?
    private(set) var maskPassCount = 0

    init?(_ programs: ViewportPrograms) {
        let device = programs.device
        let texture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: Self.maskSize,
                                                               height: Self.maskSize, mipmapped: false)
        texture.storageMode = .private; texture.usage = [.renderTarget, .shaderRead]
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual; depthDescriptor.isDepthWriteEnabled = false
        func receiver(_ samples: Int) -> MTLRenderPipelineState? {
            try? programs.render("studioShadowReceiverVertex", "studioShadowReceiverFragment",
                                 samples: samples, depth: true, blend: .premultiplied)
        }
        guard let pipeline = try? programs.render("studioShadowCasterVertex", "studioShadowCasterFragment",
                                                  format: .rgba8Unorm, blend: .maximum),
              let blurPipeline = try? programs.render("blueprintContourVertex", "studioShadowBlurFragment", format: .rgba8Unorm),
              let groundPipeline = receiver(1),
              let depth = device.makeDepthStencilState(descriptor: depthDescriptor),
              let mask = device.makeTexture(descriptor: texture), let blur = device.makeTexture(descriptor: texture) else { return nil }
        let samples = ViewportRenderer.coverageSamples
        multisampledReceiver = device.supportsTextureSampleCount(samples) ? receiver(samples) : nil
        self.device = device; self.pipeline = pipeline; self.blurPipeline = blurPipeline
        self.groundPipeline = groundPipeline; self.depth = depth; self.mask = mask; self.blur = blur
    }

    func prepare(_ casters: [Caster], section: ViewportSection?, camera: Camera,
                 projection: simd_float4x4, lighting: StudioSettings.Lighting, on command: MTLCommandBuffer,
                 drawBatch: (MTLRenderCommandEncoder, [UInt32]) -> Bool) -> Receiver? {
        guard !casters.isEmpty else { cached = nil; return nil }
        let direction = shadowDirection(lighting)
        let key = Key(parts: casters.map { .init(meshID: $0.id, offset: $0.offset, rotation: $0.rotation) }, section: section, direction: direction)
        if let cached, cached.key == key, cached.completed.withLock({ $0 }) {
            return cached.receiver.facesCamera(camera, projection: projection) ? cached.receiver : nil
        }
        let retained = casters.filter { $0.bounds?.canCast(in: section) ?? true }
        guard let receiver = receiver(for: retained, direction: direction), receiver.facesCamera(camera, projection: projection) else { return nil }
        // Retire the old key before reusing textures so a failed command cannot publish stale reuse.
        cached = nil
        guard encodeMask(retained, receiver: receiver, direction: direction, section: section, on: command, drawBatch: drawBatch),
              encodeBlur(mask, writingTo: blur, direction: SIMD2(1, 0), on: command),
              encodeBlur(blur, writingTo: mask, direction: SIMD2(0, 1), on: command) else { return nil }
        let completed = OSAllocatedUnfairLock(initialState: false)
        command.addCompletedHandler { cmd in
            let succeeded = cmd.status == .completed
            completed.withLock { $0 = succeeded }
        }
        cached = Cached(key: key, receiver: receiver, completed: completed)
        maskPassCount += 1
        return receiver
    }

    private func receiver(for casters: [Caster], direction: SIMD2<Double>) -> Receiver? {
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        for caster in casters {
            if let bounds = caster.bounds { low = simd_min(low, bounds.minimum); high = simd_max(high, bounds.maximum) }
        }
        let diagonal = simd_length(high - low)
        guard diagonal.isFinite, diagonal > 0 else { return nil }
        let floor = low.z - diagonal * 0.0005
        let near = direction * (low.z - floor), far = direction * (high.z - floor)
        let lower = SIMD2(low.x, low.y) + simd_min(near, far), upper = SIMD2(high.x, high.y) + simd_max(near, far)
        // Square texels keep the penumbra round and leave margin for the 30-texel blur kernel.
        let side = max(simd_reduce_max(upper - lower), diagonal * 0.25) * 1.25
        guard side.isFinite, side > 0 else { return nil }
        return Receiver(center: SIMD3((lower + upper) / 2, floor), size: SIMD2(repeating: side))
    }

    private func encodeMask(_ casters: [Caster], receiver: Receiver, direction: SIMD2<Double>,
                            section: ViewportSection?, on command: MTLCommandBuffer,
                            drawBatch: (MTLRenderCommandEncoder, [UInt32]) -> Bool) -> Bool {
        var starts: [UInt32] = [], origins: [SIMD4<Float>] = []
        starts.reserveCapacity(casters.count)
        for caster in casters {
            starts.append(UInt32(origins.count))
            let translation = caster.offset - receiver.center
            if let rotation = caster.rotation {
                let q = rotation.quaternion
                origins.append(contentsOf: caster.origins.lazy.map {
                    SIMD4(SIMD3<Float>(rotation.pivot + q.act($0 - rotation.pivot) + translation), 0)
                })
            } else {
                origins.append(contentsOf: caster.origins.lazy.map { SIMD4(SIMD3<Float>($0 + translation), 0) })
            }
        }
        guard !origins.isEmpty else { return false }
        let byteCount = origins.count * MemoryLayout<SIMD4<Float>>.stride
        let originsBuffer: MTLBuffer? = byteCount <= 4_096 ? nil
            : origins.withUnsafeBytes { $0.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: byteCount, options: .storageModeShared) } }
        guard byteCount <= 4_096 || originsBuffer != nil else { return false }
        let pass = MTLRenderPassDescriptor()
        let target = pass.colorAttachments[0]!
        target.texture = mask; target.clearColor = MTLClearColorMake(0, 0, 0, 0)
        target.loadAction = .clear; target.storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setCullMode(.none)
        if let originsBuffer { encoder.setVertexBuffer(originsBuffer, offset: 0, index: 1) }
        else { origins.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: byteCount, index: 1) } }
        encoder.vertexValue(SIMD4<Float>(lowHalf: SIMD2<Float>(2 / receiver.size), highHalf: SIMD2<Float>(direction)), at: 2)
        if section == nil {
            encoder.fragmentValue(SIMD4<Float>.zero, at: 0)
            if drawBatch(encoder, starts) { encoder.endEncoding(); return true }
        }
        let clipping = section.map { SIMD4<Float>($0.equation(relativeTo: receiver.center)) }
        var previousRotation: SIMD4<Float>?, previousPlane: SIMD4<Float>?
        for (index, caster) in casters.enumerated() {
            let plane = caster.bounds == nil ? .zero : (clipping ?? .zero)
            let rotation = caster.rotation.map { SIMD4<Float>($0.quaternion.vector) } ?? .zero
            if rotation != previousRotation { encoder.vertexValue(rotation, at: 4); previousRotation = rotation }
            if plane != previousPlane { encoder.fragmentValue(plane, at: 0); previousPlane = plane }
            encoder.setVertexBuffer(caster.vertices, offset: 0, index: 0)
            encoder.vertexValue(starts[index], at: 3)
            if let indices = caster.indices {
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: caster.count, indexType: .uint32,
                                              indexBuffer: indices, indexBufferOffset: 0)
            } else {
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: caster.count)
            }
        }
        encoder.endEncoding()
        return true
    }

    private func encodeBlur(_ source: MTLTexture, writingTo target: MTLTexture, direction: SIMD2<Float>,
                            on command: MTLCommandBuffer) -> Bool {
        command.drawScreen(blurPipeline, into: target) { encoder in
            encoder.setFragmentTexture(source, index: 0)
            encoder.fragmentValue(direction, at: 0)
        }
    }

    func draw(_ receiver: Receiver, camera: Camera, projection: simd_float4x4,
              pipeline: MTLRenderPipelineState?, in encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(pipeline ?? groundPipeline)
        encoder.setDepthStencilState(depth)
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        encoder.vertexValue(SIMD4(SIMD3<Float>(receiver.center - camera.center), 0), at: 0)
        encoder.vertexValue(SIMD2<Float>(receiver.size), at: 1)
        encoder.vertexValue(projection, at: 2)
        encoder.setFragmentTexture(mask, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
}
