#if DEBUG
import Accelerate
#endif
import CoreGraphics
import Foundation
import MacCadCore
import MacCadSketch
import MetalKit
import os
import simd

extension MTLRenderCommandEncoder {
    func vertexValue<T: BitwiseCopyable>(_ value: T, at index: Int) {
        var copy = value
        setVertexBytes(&copy, length: MemoryLayout<T>.stride, index: index)
    }

    func fragmentValue<T: BitwiseCopyable>(_ value: T, at index: Int) {
        var copy = value
        setFragmentBytes(&copy, length: MemoryLayout<T>.stride, index: index)
    }
}

extension MTLCommandBuffer {
    // Screen-space effects all use a single oversized triangle with no depth attachment.
    func drawScreen(_ pipeline: MTLRenderPipelineState, into target: MTLTexture, load: MTLLoadAction = .dontCare,
                    resolve: MTLTexture? = nil, scissor: MTLScissorRect? = nil,
                    bind: (MTLRenderCommandEncoder) -> Void) -> Bool {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = target; color.loadAction = load; color.resolveTexture = resolve
        color.storeAction = resolve == nil ? .store : .multisampleResolve
        guard let encoder = makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        if let scissor { encoder.setScissorRect(scissor) }
        bind(encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}

// A document, its movie and its still exports share immutable Metal programs.
@MainActor
final class ViewportPrograms {
    enum Blend { case opaque, alpha, premultiplied, occlusion, maximum }

    private struct Key: Hashable {
        let vertex, fragment: String
        let format: MTLPixelFormat
        let samples: Int
        let depth: Bool
        let blend: Blend
    }

    private static var current: ViewportPrograms?
    let device: MTLDevice
    private let library: MTLLibrary
    private var renderStates: [Key: MTLRenderPipelineState] = [:]
    private var kernels: [String: MTLComputePipelineState] = [:]

    static func shared(on device: MTLDevice) throws -> ViewportPrograms {
        if let current, current.device === device { return current }
        let programs = try ViewportPrograms(device)
        current = programs
        return programs
    }

    private init(_ device: MTLDevice) throws {
        self.device = device
        library = try device.makeDefaultLibrary(bundle: .main)
    }

    func compute(_ name: String) -> MTLComputePipelineState? {
        if let cached = kernels[name] { return cached }
        guard let kernel = library.makeFunction(name: name) else { return nil }
        kernels[name] = try? device.makeComputePipelineState(function: kernel)
        return kernels[name]
    }

    func render(_ vertex: String, _ fragment: String, format: MTLPixelFormat = .bgra8Unorm,
                samples: Int = 1, depth: Bool = false, blend: Blend = .opaque) throws -> MTLRenderPipelineState {
        let key = Key(vertex: vertex, fragment: fragment, format: format, samples: samples, depth: depth, blend: blend)
        if let cached = renderStates[key] { return cached }
        guard let v = library.makeFunction(name: vertex), let f = library.makeFunction(name: fragment) else {
            throw ViewportRenderer.Failure.shaders
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = v; descriptor.fragmentFunction = f; descriptor.rasterSampleCount = samples
        if depth { descriptor.depthAttachmentPixelFormat = .depth32Float }
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = format; color.isBlendingEnabled = blend != .opaque
        if fragment == "studioDepthFragment" { color.writeMask = [] }
        switch blend {
        case .opaque: break
        case .maximum: color.rgbBlendOperation = .max
        case .alpha, .premultiplied, .occlusion:
            color.sourceRGBBlendFactor = blend == .alpha ? .sourceAlpha : .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one; color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            if blend == .occlusion { color.writeMask = [.red, .green, .blue] }
        }
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        renderStates[key] = pipeline
        return pipeline
    }
}

@MainActor
final class ViewportRenderer {
    enum Failure: LocalizedError {
        case unavailable, shaders, allocation, presentation, viewportImage, rayTracing

        var errorDescription: String? {
            switch self {
            case .unavailable: "A Metal device and command queue are required."
            case .shaders: "The MacCad viewport shaders could not be loaded."
            case .allocation: "Metal could not allocate the viewport buffers."
            case .presentation: "Metal could not render the assembly presentation."
            case .viewportImage: "Metal could not render the viewport image."
            case .rayTracing: "Metal could not trace this scene. Try hiding some solids or using standard Studio lighting."
            }
        }
    }

    struct Vertex: Sendable {
        let positionAndOrigin: SIMD4<UInt32>
        let normal: SIMD4<Float>
        let color: SIMD4<Float>

        init(_ position: SIMD3<Float>, normal: SIMD3<Float> = .zero, color: SIMD3<Float>, opacity: Float = 1,
             originIndex: Int = 0, grainCoordinate: Float = 0) {
            positionAndOrigin = SIMD4(position.x.bitPattern, position.y.bitPattern, position.z.bitPattern, UInt32(originIndex))
            self.normal = SIMD4(normal, grainCoordinate)
            self.color = SIMD4(color, opacity)
        }
    }

    // Triple-buffered grow-on-demand shared MTLBuffer ring to eliminate per-frame allocations.
    private struct BufferRing {
        private var buffers: [MTLBuffer?] = [nil, nil, nil]
        private var slot = 0

        mutating func next(device: MTLDevice, length: Int, minimum: Int = 4_096) -> MTLBuffer? {
            let i = slot; slot = (i + 1) % buffers.count
            if let existing = buffers[i], existing.length >= length { return existing }
            guard let created = device.makeBuffer(length: max(length, minimum), options: .storageModeShared) else { return nil }
            buffers[i] = created
            return created
        }

        mutating func upload<T>(_ values: [T], device: MTLDevice) -> MTLBuffer? {
            let bytes = values.count * MemoryLayout<T>.stride
            guard bytes > 0, let buffer = next(device: device, length: bytes) else { return nil }
            _ = values.withUnsafeBytes { memcpy(buffer.contents(), $0.baseAddress!, $0.count) }
            return buffer
        }
    }

    private enum OriginBatch: Int, CaseIterable {
        case world, bodies, sketches, selection, section, holeGuide, interference, planes, referenceRepair, directComparison, flexible, membranes
    }

    private struct GridOrigins {
        private static let cellWidth = 64.0
        private(set) var origins: [SIMD3<Double>] = []
        private var indices: [SIMD3<Double>: Int] = [:]
        private var lastOrigin: SIMD3<Double>?
        private var lastIndex = 0

        mutating func vertex(_ position: SIMD3<Double>, relativeTo origin: SIMD3<Double>,
                             normal: SIMD3<Float> = .zero, color: SIMD3<Float>, opacity: Float = 1) -> Vertex {
            let cell: SIMD3<Double> = simd_reduce_max(simd_abs(position)) <= Self.cellWidth / 2
                ? .zero : (position / Self.cellWidth).rounded(.toNearestOrEven) * Self.cellWidth
            let cellOrigin = origin + cell
            if lastOrigin != cellOrigin {
                if let index = indices[cellOrigin] { lastIndex = index }
                else { lastIndex = origins.count; indices[cellOrigin] = lastIndex; origins.append(cellOrigin) }
                lastOrigin = cellOrigin
            }
            let grain = normal == .zero ? 0 : Float(simd_dot(position, SIMD3(0.018, 1, 0.78)))
            return Vertex(SIMD3<Float>(position - cell), normal: normal, color: color, opacity: opacity,
                          originIndex: lastIndex, grainCoordinate: grain)
        }
    }

    private struct Overlay { let buffer: MTLBuffer; let count: Int; let primitive: MTLPrimitiveType }

    private struct CachedMesh {
        let vertices: MTLBuffer, indices: MTLBuffer, indexCount: Int
        let edges: Overlay?, tangentEdges: Overlay?
        var origins: [SIMD3<Double>]
        let faces: [UInt32: [Range<Int>]]
        var shadowBounds: StudioGroundShadow.Bounds? = nil
        var drawSphere: SIMD4<Double>? = nil
        var turnedAxis = 2

        func placed(at origin: SIMD3<Double>) -> Self {
            guard origin != .zero else { return self }
            var copy = self
            copy.origins = origins.map { $0 + origin }
            copy.shadowBounds = shadowBounds?.translated(by: origin)
            copy.drawSphere = drawSphere.map { $0 + SIMD4(origin, 0) }
            return copy
        }

        var allocatedBytes: Int {
            vertices.allocatedSize + indices.allocatedSize
                + (edges?.buffer.allocatedSize ?? 0) + (tangentEdges?.buffer.allocatedSize ?? 0)
        }
    }

    private struct ActiveBody {
        let id: UUID, bufferID: UUID, mesh: CachedMesh, color: SIMD3<Float>?
        var originOffset = 0
        var localSurface: (origin: SIMD3<Double>, vertices: [DisplayMesh.Vertex])?
    }

    struct BodyRotation: Hashable {
        let pivot, axis: SIMD3<Double>
        let angle: Double
        var quaternion: simd_quatd { simd_quatd(angle: angle, axis: axis) }
    }

    private struct BodyOriginKey: Hashable {
        let meshID: UUID, translation: SIMD3<Double>, rotation: BodyRotation?
    }

    private final class AssemblyBatch {
        @MainActor private static weak var last: AssemblyBatch?
        let ids: [UUID]
        let vertices, indices: MTLBuffer
        let indexStarts, wireStarts: [Int]
        let preparation: MTLCommandBuffer

        @MainActor static func prepare(_ bodies: [ActiveBody], device: MTLDevice, queue: MTLCommandQueue,
                                       pipeline: MTLComputePipelineState) -> AssemblyBatch? {
            if let last, last.vertices.device === device, last.preparation.status == .completed,
               last.ids.elementsEqual(bodies, by: { $0 == $1.bufferID }) { return last }
            let batch = AssemblyBatch(bodies, device: device, queue: queue, pipeline: pipeline)
            last = batch
            return batch
        }

        init?(_ bodies: [ActiveBody], device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLComputePipelineState) {
            var faces = 0, lines = 0, count = 0
            let stride = MemoryLayout<Vertex>.stride
            for body in bodies {
                guard body.mesh.origins.count <= 65536 else { return nil }
                faces += body.mesh.vertices.length / stride
                lines += body.mesh.edges?.count ?? 0
                count += body.mesh.indexCount
            }
            let wireStride = MemoryLayout<SIMD4<UInt32>>.stride
            let wireBase = stride * faces / wireStride
            let bytes = wireStride * (wireBase + lines), indexBytes = count * MemoryLayout<UInt32>.stride
            // Large mixed assemblies otherwise issue a draw per part per pass.
            // Keep the smaller budget on constrained devices and smaller scenes.
            let budget = bodies.count >= 512 && device.recommendedMaxWorkingSetSize >= 8 << 30 ? 48 : 24
            guard bytes + indexBytes <= budget * 1024 * 1024,
                  let vertices = device.makeBuffer(length: bytes, options: .storageModePrivate),
                  let indices = device.makeBuffer(length: indexBytes, options: .storageModePrivate),
                  let command = queue.makeCommandBuffer(),
                  let encoder = command.makeComputeCommandEncoder(dispatchType: .concurrent) else { return nil }
            command.label = "Prepare assembly draws"
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(vertices, offset: 0, index: 3)
            encoder.setBuffer(indices, offset: 0, index: 4)
            let threads = MTLSize(width: min(256, pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1)
            var start = SIMD4<UInt32>(0, UInt32(wireBase), 0, 0)
            var indexStarts = [Int](), wireStarts = [Int]()
            indexStarts.reserveCapacity(bodies.count + 1); wireStarts.reserveCapacity(bodies.count + 1)
            for (index, body) in bodies.enumerated() {
                let mesh = body.mesh
                indexStarts.append(Int(start.z)); wireStarts.append(Int(start.y))
                var sizes = SIMD4<UInt32>(UInt32(mesh.vertices.length / stride), UInt32(mesh.edges?.count ?? 0),
                                          UInt32(mesh.indexCount), 0)
                start.w = UInt32(index) << 16
                encoder.setBuffer(mesh.vertices, offset: 0, index: 0)
                encoder.setBuffer(mesh.edges?.buffer ?? mesh.vertices, offset: 0, index: 1)
                encoder.setBuffer(mesh.indices, offset: 0, index: 2)
                encoder.setBytes(&start, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 5)
                encoder.setBytes(&sizes, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 6)
                encoder.dispatchThreads(MTLSize(width: Int(simd_reduce_max(sizes)), height: 1, depth: 1),
                                        threadsPerThreadgroup: threads)
                start &+= sizes
            }
            indexStarts.append(Int(start.z)); wireStarts.append(Int(start.y))
            encoder.endEncoding()
            command.commit()
            ids = bodies.map(\.bufferID); self.preparation = command
            self.vertices = vertices; self.indices = indices
            self.indexStarts = indexStarts; self.wireStarts = wireStarts
        }
    }

    private struct AssemblyTransform {
        let rotation: SIMD4<Float>
        let origin: SIMD4<UInt32>
    }

    // Both packed and instanced draws support frustum-culled subsets in exact document order.
    private enum AssemblyDraws {
        case packed(AssemblyBatch)
        case instanced([Range<Int>])

        var ready: Bool {
            if case .packed(let mesh) = self { return mesh.preparation.status == .completed }
            return true
        }

        var isInstanced: Bool { if case .instanced = self { true } else { false } }

        static func instances(_ bodies: [ActiveBody], includeShortRuns: Bool = false) -> Self? {
            var runs = [Range<Int>](), first = 0
            for i in 1...bodies.count where i == bodies.count || bodies[i].bufferID != bodies[first].bufferID {
                guard includeShortRuns || runs.count < bodies.count / 4, bodies[first].mesh.origins.count <= 65536 else { return nil }
                runs.append(first..<i); first = i
            }
            return .instanced(runs)
        }

        func encode(_ encoder: MTLRenderCommandEncoder, bodies: [ActiveBody], drawIndices: [Int], wires: Bool,
                    transparentStart: Int?, blending: MTLRenderPipelineState? = nil) {
            guard !drawIndices.isEmpty else { return }
            if wires {
                let stride: UInt32 = isInstanced ? UInt32(MemoryLayout<Vertex>.stride / MemoryLayout<SIMD4<UInt32>>.stride) : 1
                encoder.vertexValue(stride, at: 8)
            }
            switch self {
            case .packed(let mesh):
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                var runStart = 0
                for i in 1...drawIndices.count where i == drawIndices.count || i == transparentStart || drawIndices[i] != drawIndices[i - 1] + 1 {
                    if runStart == transparentStart, let blending { encoder.setRenderPipelineState(blending) }
                    let lo = drawIndices[runStart], hi = drawIndices[i - 1] + 1
                    if wires {
                        let start = mesh.wireStarts[lo], count = mesh.wireStarts[hi] - start
                        if count > 0 { encoder.drawPrimitives(type: .line, vertexStart: start, vertexCount: count) }
                    } else {
                        let start = mesh.indexStarts[lo], count = mesh.indexStarts[hi] - start
                        if count > 0 {
                            encoder.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint32,
                                                          indexBuffer: mesh.indices, indexBufferOffset: start * MemoryLayout<UInt32>.stride)
                        }
                    }
                    runStart = i
                }
            case .instanced(let runs):
                func drawRun(_ first: Int, _ i: Int) {
                    let mesh = bodies[drawIndices[first]].mesh
                    if wires {
                        if let edges = mesh.edges {
                            encoder.setVertexBuffer(edges.buffer, offset: 0, index: 0)
                            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: edges.count,
                                                   instanceCount: i - first, baseInstance: first)
                        }
                    } else {
                        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                                      indexBuffer: mesh.indices, indexBufferOffset: 0,
                                                      instanceCount: i - first, baseVertex: 0, baseInstance: first)
                    }
                }
                if drawIndices.count == bodies.count, transparentStart == nil {
                    for run in runs { drawRun(run.lowerBound, run.upperBound) }
                } else {
                    var first = 0
                    for i in 1...drawIndices.count where i == drawIndices.count || i == transparentStart || bodies[drawIndices[i]].bufferID != bodies[drawIndices[first]].bufferID {
                        if first == transparentStart, let blending { encoder.setRenderPipelineState(blending) }
                        drawRun(first, i)
                        first = i
                    }
                }
            }
        }
    }

    private lazy var packPipeline: MTLComputePipelineState? = programs.compute("packAssembly")
    private var assemblyBatch: AssemblyDraws?
    private var triedBatch = false
    private var navigationBatch: AssemblyDraws?
    private var triedNavigationBatch = false

    // The first frame uses the dynamic rings. A second camera-only draw earns
    // immutable buffers, which may safely outlive any number of in-flight frames.
    private struct Stationary {
        var started = false
        var saved: (poses: MTLBuffer, styles: MTLBuffer, base: UInt32, finish: StudioSettings.Finish?,
                    glass: [Int], rotations: [Int: BodyRotation])?
    }
    private var stationary = Stationary(), navigationStationary = Stationary()
    var allowsStationaryReuse = true
    private(set) var reusedFrameCount = 0
    var allowsAssemblyBatch = true
    var allowsInstancing = true {
        didSet {
            if oldValue != allowsInstancing {
                assemblyBatch = nil; triedBatch = false
                navigationBatch = nil; triedNavigationBatch = false
            }
        }
    }
    private(set) var instancedDrawCount = 0
    private(set) var batchDrawCount = 0

    private struct GeometryPipelines {
        let batch, translucentBatch, wires: MTLRenderPipelineState?
        let surface, datum: MTLRenderPipelineState
    }

    private struct BlueprintPipelines {
        let geometry: GeometryPipelines
        let stroke, contour, composite: MTLRenderPipelineState
    }

    private struct BlueprintTargets { let color, depth, resolved: MTLTexture }

    private struct BlueprintStroke {
        let pipeline: MTLRenderPipelineState
        let pixels: SIMD2<Float>
        let style: BlueprintWireStyle
        let fringe: Float
    }

    // A shaft and a thin flange have the same two radial extents; keep Z on ties.
    nonisolated static func turningAxis(size: SIMD3<Double>) -> Int {
        let largest = max(size.x, size.y, size.z)
        let radialDelta = SIMD3(abs(size.y - size.z), abs(size.z - size.x), abs(size.x - size.y))
        let candidate = radialDelta.x < radialDelta.y ? 0 : 1
        let radiusSpan = max(size[(candidate + 1) % 3], size[(candidate + 2) % 3])
        guard radiusSpan > 0, radialDelta[candidate] <= 0.02 * radiusSpan,
              radialDelta[candidate] + 0.005 * largest < min(radialDelta.z, radialDelta[1 - candidate]) else { return 2 }
        return candidate
    }

    private struct SurfaceFinish {
        let color: SIMD3<Float>
        let response: SIMD4<Float>
        var optical = SIMD2<Float>(1, 1)

        init?(_ preset: BodyAppearancePreset) {
            guard let m = preset.studioMaterial else { return nil }
            if case .custom(let finish) = preset {
                optical = SIMD2(Float(finish.opacity ?? 1), Float(finish.reflectivity ?? 1))
            }
            color = m.color
            response = SIMD4(m.metallic, m.roughness, m.scale, m.detail)
        }

        init(_ finish: StudioSettings.Finish, base: SIMD3<Float>) {
            switch finish {
            case .original: color = base; response = SIMD4(0.22, 0.32, 0, 0)
            case .metallic: color = SIMD3<Float>(187, 196, 204) / 255; response = SIMD4(0.65, 0.48, 0, 0)
            case .powder: color = base; response = SIMD4(0, 0.85, 0, 0)
            }
        }
    }

    private struct SurfaceStyle {
        let tint, response: SIMD4<Float>
        var decalU = SIMD4<Float>.zero
        var decalV = SIMD4<Float>.zero
        var optical = SIMD2<Float>(1, 1)
    }

    private var decalCache: (UUID, StudioDecal, StudioDecalPlacement, MTLTexture)?

    private func decalSurface(_ decal: StudioDecal, mesh: DisplayMesh) -> (StudioDecalPlacement, MTLTexture)? {
        if let cache = decalCache, cache.0 == mesh.bufferID {
            var artwork = cache.1; artwork.finish = decal.finish; artwork.opacity = decal.opacity
            if artwork == decal { return (cache.2, cache.3) }
        }
        guard let placement = StudioDecalPlacement(decal, mesh: mesh),
              let texture = makeTexture(.rgba8Unorm, width: decal.width, height: decal.height, usage: .shaderRead) else { return nil }
        decal.pixels.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, decal.width, decal.height), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: decal.width * 4)
        }
        decalCache = (mesh.bufferID, decal, placement, texture)
        return (placement, texture)
    }

    struct InteractionColors { let accent, alternate, ink: SIMD3<Float> }

    struct BodyAppearance {
        var previewHighlights = IndexSet()
        var selectedBodies = IndexSet()
        var tools = IndexSet()
        var showingRoles = false
        var checkingInterference = false
        var changedBodies = IndexSet()
        var increasedContrast = false
        var light = false
        var showsTangentEdges = false
        var presets: [Int: BodyAppearancePreset] = [:]
        var sources: [(CADID?, DisplayMesh)] = []
        var coatings: [CADID: [String: BodyAppearancePreset]] = [:]
        var interactionColors: InteractionColors?
    }

    struct PresentationBody: Sendable {
        let mesh: DisplayMesh
        let offset: SIMD3<Double>
        let color: SIMD3<Float>
    }

    struct PresentationView: Sendable {
        let origin, right, towardViewer: SIMD3<Double>
        let bounds: CGRect
        let depth: ClosedRange<Double>
        let width, height: Int

        /// Expand only the letterboxed axis to retain an identical scale in X and Y.
        var fittedBounds: CGRect {
            let unitsPerPixel = max(bounds.width / CGFloat(width), bounds.height / CGFloat(height))
            let w = CGFloat(width) * unitsPerPixel, h = CGFloat(height) * unitsPerPixel
            return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        }

        func transform(in bounds: CGRect) -> simd_float4x4 {
            let up = simd_cross(towardViewer, right)
            let horizontal = 2 * right / Double(bounds.width), vertical = 2 * up / Double(bounds.height)
            let span = depth.upperBound - depth.lowerBound, padding = max(span * 0.001, 0.001)
            let depthScale = 1 / (span + 2 * padding), z = -towardViewer * depthScale
            return simd_float4x4(columns: (
                SIMD4(Float(horizontal.x), Float(vertical.x), Float(z.x), 0),
                SIMD4(Float(horizontal.y), Float(vertical.y), Float(z.y), 0),
                SIMD4(Float(horizontal.z), Float(vertical.z), Float(z.z), 0),
                SIMD4(Float(-2 * bounds.midX / bounds.width), Float(-2 * bounds.midY / bounds.height),
                      Float((depth.upperBound + padding) * depthScale), 1)
            ))
        }
    }

    struct PresentationImage: Sendable {
        let image: CGImage
        let bounds: CGRect
        let visibleAnchors: [SIMD2<Double>?]
    }

    struct CaptureFraming: Sendable {
        let sourceAspect: Float
        let clipScale: SIMD2<Float>

        init(sourceAspect: Float, outputAspect: Float) {
            self.sourceAspect = sourceAspect
            clipScale = SIMD2(min(1, sourceAspect / outputAspect), min(1, outputAspect / sourceAspect))
        }

        func transform(_ projection: simd_float4x4) -> simd_float4x4 {
            let s = SIMD4(clipScale.x, clipScale.y, 1, 1)
            return simd_float4x4(columns: (projection.columns.0 * s, projection.columns.1 * s,
                                           projection.columns.2 * s, projection.columns.3 * s))
        }
    }

    private struct PresentationSurface { let mesh: CachedMesh; let originStart: UInt32; let color: SIMD3<Float> }

    let device: MTLDevice
    private let programs: ViewportPrograms
    let queue: MTLCommandQueue
    static let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false)
    private let geometryPipelines: GeometryPipelines
    private let blueprintStrokePipeline, blueprintContourPipeline, studioFocusPipeline, studioBackdropPipeline: MTLRenderPipelineState
    private let studioBackdropMSAA: MTLRenderPipelineState?
    private var studioFocusTarget: MTLTexture?
    private var studioProbe: (probe: StudioSettings.EnvironmentProbe, texture: MTLTexture)?
    private var studioTargets: (color: MTLTexture, depth: MTLTexture)?
    private let blueprintPipelines: BlueprintPipelines?
    private var blueprintTargets: BlueprintTargets?
    private lazy var studioGroundShadow = StudioGroundShadow(programs)
    private(set) var studioGroundShadowMaskPassCount = 0
    private lazy var studioAmbientOcclusion = StudioAmbientOcclusion(programs)
    private(set) var studioAmbientOcclusionPassCount = 0
    private lazy var tracePipelines = TracePipelines(programs)
    private var traceGeometry: TraceGeometry?
    private(set) var traceBuildCount = 0
    nonisolated static let coverageSamples = 4
    private let faceDepth, edgeDepth, diagnosticDepth: MTLDepthStencilState
    private let axes: MTLBuffer

    // Metal buffers are completely populated before publication and never
    // written again. Per-instance placement only mutates a copy of the metadata.
    private final class Upload: @unchecked Sendable {
        let mesh: CachedMesh
        init(_ mesh: CachedMesh) { self.mesh = mesh }
    }
    private struct SharedUpload { weak var upload: Upload? }
    private static var liveUploads: [UUID: SharedUpload] = [:]
    private static var nextSweep = 1024
    private var meshCache: [UUID: Upload] = [:]
    private(set) var meshBuildCount = 0
    static let isolationBufferBudget = 32 * 1024 * 1024
    private var activeBodies: [ActiveBody] = []
    private var activeBufferCount = 0
    private var navigationBodies: [ActiveBody] = []
    private var navigationOrigins: [SIMD3<Double>] = []
    private(set) var navigationTriangleCount = 0
    var hasNavigationMeshes: Bool { !navigationBodies.isEmpty }
    private var drawIndices: [Int] = []
    private var transparentStart: Int?
    private var transparentBodies = [(index: Int, depth: Double)]()
    var submittedBodyCount: Int { drawIndices.count }
    private var bodyOffsets: [SIMD3<Double>] = []
    private var independentOrigins = false
    private var bodyRotations: [Int: BodyRotation] = [:]
    private var rotatedBounds: [Int: StudioGroundShadow.Bounds] = [:]
    private var usesVertexColor = false
    private var origins: [[SIMD3<Double>]] = OriginBatch.allCases.map { $0 == .world ? [.zero] : [] }
    private var originOffsetsScratch: [SIMD4<Float>] = []
    private var originRing = BufferRing()
    private var poseRing = BufferRing()
    private var shadowPoseRing = BufferRing(), normalPoseRing = BufferRing()
    private lazy var shadowBatchPipeline = try? programs.render("assemblyShadowVertex", "studioShadowCasterFragment",
                                                               format: .rgba8Unorm, blend: .maximum)
    private lazy var normalBatchPipeline = try? programs.render("assemblyVertex", "studioAONormalsFragment",
                                                               format: .rgba8Unorm, depth: true)
    private var styleRing = BufferRing()
    private var traceMaterialRing = BufferRing()
    var bodyAppearance = BodyAppearance() {
        didSet { stationary = Stationary(); navigationStationary = Stationary() }
    }
    var flexibleScene: FlexibleScene?
    private var serviceInputs = [FlexibleScene.ServiceLine]()
    private var flexibleInputs = [FlexibleComponent]()
    private var flexibleDraws: [(vertices: MTLBuffer, indices: MTLBuffer, count: Int, preset: BodyAppearancePreset)] = []

    private struct MembranePipelines { let single, multisample: MTLRenderPipelineState; let indices: MTLBuffer }
    private lazy var membranePipelines: MembranePipelines? = {
        @MainActor func pipeline(_ samples: Int) throws -> MTLRenderPipelineState {
            try programs.render("membraneVertex", "viewportFragment", samples: samples, depth: true, blend: .alpha)
        }
        guard let single = try? pipeline(1),
              let multisample = try? pipeline(blueprintPipelines == nil ? 1 : Self.coverageSamples),
              let indices = Self.buffer(device, values: MembranePatch.indices) else { return nil }
        return MembranePipelines(single: single, multisample: multisample, indices: indices)
    }()
    private var membranePatches: [MembranePatch] = []
    private(set) var gpuMembraneCount = 0
    var allowsGPUMembranes = true {
        didSet { if oldValue != allowsGPUMembranes { flexibleInputs = [] } }
    }

    private func makeTexture(_ format: MTLPixelFormat, width: Int, height: Int, storage: MTLStorageMode = .shared,
                             usage: MTLTextureUsage = .renderTarget, samples: Int = 1, mipmapped: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: mipmapped)
        d.storageMode = storage; d.usage = usage
        if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
        return device.makeTexture(descriptor: d)
    }

    private func prepareFlexibleSurfaces() -> Bool {
        guard let flexibleScene else {
            if !flexibleDraws.isEmpty || !flexibleInputs.isEmpty || !membranePatches.isEmpty {
                flexibleDraws = []; flexibleInputs = []; serviceInputs = []; membranePatches = []
                origins[OriginBatch.flexible.rawValue] = []; origins[OriginBatch.membranes.rawValue] = []
            }
            return true
        }
        var transforms = [CADID: AssemblyRigidPose]()
        for (i, source) in bodyAppearance.sources.enumerated() {
            guard let id = source.0 else { continue }
            let r = bodyRotations[i], pivot = r?.pivot ?? .zero
            let q = r?.quaternion ?? AssemblyRigidPose.identity.rotation
            let delta = bodyOffsets.indices.contains(i) ? bodyOffsets[i] : .zero
            transforms[id] = .init(rotation: q, translation: pivot - q.act(pivot) + delta)
        }
        let items = flexibleScene.posed(transforms)
        guard items != flexibleInputs || flexibleScene.services != serviceInputs else { return true }
        var grid = GridOrigins()
        membranePatches.removeAll(keepingCapacity: true)
        origins[OriginBatch.membranes.rawValue].removeAll(keepingCapacity: true)
        var draws = flexibleDraws; draws.removeAll(keepingCapacity: true)
        for kind in FlexibleComponent.Kind.allCases {
            var surface = FlexibleSurface()
            if kind == .cable {
                for line in flexibleScene.services { surface.append(path: line.points, size: line.radius) }
            }
            for item in items where item.kind == kind {
                if kind == .membrane, allowsGPUMembranes, membranePipelines != nil, let patch = MembranePatch(item: item) {
                    membranePatches.append(patch); origins[OriginBatch.membranes.rawValue].append(item.anchors[0].point)
                } else if let shape = try? item.evaluate() { surface.append(item, shape) }
            }
            guard !surface.indices.isEmpty else { continue }
            let preset: BodyAppearancePreset = switch kind {
            case .belt: .leather; case .spring: .polishedSteel; case .cable: .agedBrass; case .membrane: .wovenLinen
            }
            let vertices = surface.vertices.map {
                grid.vertex($0.position, relativeTo: .zero, normal: SIMD3<Float>($0.normal),
                            color: SIMD3<Float>($0.position), opacity: kind == .membrane ? 0.82 : 1)
            }
            guard let vb = Self.buffer(device, values: vertices), let ib = Self.buffer(device, values: surface.indices) else { return false }
            draws.append((vb, ib, surface.indices.count, preset))
        }
        serviceInputs = flexibleScene.services
        flexibleInputs = items; flexibleDraws = draws; origins[OriginBatch.flexible.rawValue] = grid.origins
        return true
    }

    private var selectedFaces: [Int: [Range<Int>]] = [:]
    private var selectionTint = SIMD3<Float>.zero
    private var sketchLines, holePlacement, interference, profileDiagnostic, sectionFill, sectionOutline, referenceRepair: Overlay?
    private var selection: [Overlay] = [], datums: [Overlay] = [], interiorPlane: [Overlay] = []
    private var sectionGeometryID: UUID?
    private var sectionRanges: [BodyVersion: (fill: Range<Int>, outline: Range<Int>)] = [:]
    var focusedSectionBody: BodyVersion?
    private var comparisonIDs: [UUID] = []
    private var comparisonBuffers: Set<UUID> = []
    private var comparisonMeshes: [CachedMesh] = []
    private var contextCount = 0

    func setDirectComparison(_ meshes: [DisplayMesh], context: [DisplayMesh] = []) {
        if meshes.isEmpty && context.isEmpty && comparisonIDs.isEmpty { return }
        let all = context + meshes
        let ids = all.map(\.id)
        guard ids != comparisonIDs || contextCount != context.count || comparisonMeshes.count != all.count else { return }
        comparisonIDs = ids
        // The parent assembly can disappear without changing any active body.
        // Release its cached uploads while preserving shared instances and
        // unrelated isolated-body buffers.
        let next = Set(all.map(\.bufferID))
        if !comparisonBuffers.isEmpty {
            comparisonBuffers.subtract(next)
            comparisonBuffers.subtract(activeBodies.lazy.map(\.bufferID))
            for id in comparisonBuffers { meshCache[id] = nil }
        }
        comparisonBuffers = next
        try? prepareUploads(all)
        comparisonMeshes = context.compactMap { try? cachedMesh(for: $0) }
        contextCount = comparisonMeshes.count
        comparisonMeshes += meshes.compactMap { try? cachedMesh(for: $0) }
        origins[OriginBatch.directComparison.rawValue] = comparisonMeshes.flatMap(\.origins)
    }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw Failure.unavailable }
        self.device = device; self.queue = queue
        let programs = try ViewportPrograms.shared(on: device)
        self.programs = programs
        func geometry(samples: Int) throws -> GeometryPipelines {
            try GeometryPipelines(
                batch: try? programs.render("assemblyVertex", "assemblyFragment", samples: samples, depth: true),
                translucentBatch: try? programs.render("assemblyVertex", "assemblyFragment", samples: samples, depth: true, blend: .alpha),
                wires: try? programs.render("assemblyWireVertex", "viewportFragment", samples: samples, depth: true),
                surface: programs.render("viewportVertex", "viewportFragment", samples: samples, depth: true),
                datum: programs.render("viewportVertex", "viewportFragment", samples: samples, depth: true, blend: .alpha))
        }
        geometryPipelines = try geometry(samples: 1)
        let fullScreen = "blueprintContourVertex"
        blueprintContourPipeline = try programs.render(fullScreen, "blueprintContourFragment", blend: .alpha)
        blueprintStrokePipeline = try programs.render("blueprintStrokeVertex", "blueprintStrokeFragment", depth: true, blend: .alpha)
        studioFocusPipeline = try programs.render(fullScreen, "studioFocusFragment")
        studioBackdropPipeline = try programs.render(fullScreen, "studioBackdropFragment", depth: true)
        let samples = Self.coverageSamples
        if device.supportsTextureSampleCount(samples) {
            studioBackdropMSAA = try? programs.render(fullScreen, "studioBackdropFragment", samples: samples, depth: true)
            blueprintPipelines = try BlueprintPipelines(geometry: geometry(samples: samples),
                stroke: programs.render("blueprintStrokeVertex", "blueprintStrokeFragment", samples: samples, depth: true),
                contour: programs.render(fullScreen, "blueprintAntialiasedContourFragment", samples: samples, blend: .alpha),
                composite: programs.render(fullScreen, "blueprintCompositeFragment"))
        } else { blueprintPipelines = nil; studioBackdropMSAA = nil }
        func depthState(_ compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare; d.isDepthWriteEnabled = write
            guard let state = device.makeDepthStencilState(descriptor: d) else { throw Failure.allocation }
            return state
        }
        faceDepth = try depthState(.lessEqual, write: true)
        edgeDepth = try depthState(.lessEqual, write: false)
        diagnosticDepth = try depthState(.always, write: false)
        guard let axes = Self.buffer(device, values: Self.datumAxes) else { throw Failure.allocation }
        self.axes = axes
    }

    func setMesh(_ mesh: DisplayMesh?) throws { try setMeshes(mesh.map { [$0] } ?? []) }

    func capturePresentation(_ bodies: [PresentationBody], view: PresentationView,
                             includesAnchors: Bool = true) async throws -> PresentationImage {
        try Task.checkCancellation()
        guard (1...GeometryService.maximumAssemblyBodyCount).contains(bodies.count),
              (1...4096).contains(view.width), (1...4096).contains(view.height),
              view.width * view.height <= 10_000_000, view.bounds.width > 0, view.bounds.height > 0,
              [Double(view.bounds.minX), Double(view.bounds.minY), Double(view.bounds.maxX), Double(view.bounds.maxY),
               view.depth.lowerBound, view.depth.upperBound].allSatisfy(\.isFinite),
              Self.isFinite(view.origin), abs(simd_length(view.right) - 1) < 1e-8,
              abs(simd_length(view.towardViewer) - 1) < 1e-8, abs(simd_dot(view.right, view.towardViewer)) < 1e-8,
              bodies.allSatisfy({ Self.isFinite($0.offset) && (0...1).contains($0.color.x)
                  && (0...1).contains($0.color.y) && (0...1).contains($0.color.z) }) else {
            throw Failure.presentation
        }
        let bounds = view.fittedBounds, transform = view.transform(in: bounds)
        try Task.checkCancellation()
        try prepareUploads(bodies.lazy.map(\.mesh))
        var originValues: [SIMD4<Float>] = [], originStarts: [BodyOriginKey: UInt32] = [:]
        let surfaces = try bodies.map { body in
            try Task.checkCancellation()
            let mesh = try cachedMesh(for: body.mesh)
            let key = BodyOriginKey(meshID: body.mesh.id, translation: body.offset, rotation: nil)
            let start = originStarts[key] ?? {
                let start = UInt32(originValues.count)
                originValues += mesh.origins.map { SIMD4(SIMD3<Float>($0 + body.offset - view.origin), 0) }
                originStarts[key] = start
                return start
            }()
            return PresentationSurface(mesh: mesh, originStart: start, color: body.color)
        }
        let retained = Set(bodies.map(\.mesh.bufferID)).union(activeBodies.map(\.bufferID))
        meshCache = meshCache.filter { retained.contains($0.key) }
        guard let origins = Self.buffer(device, values: originValues), let command = queue.makeCommandBuffer(),
              let color = presentationTexture(.bgra8Unorm, view, storage: .shared) else { throw Failure.allocation }
        let multisample: (color: MTLTexture, depth: MTLTexture, pipeline: MTLRenderPipelineState)? = if
            view.width * view.height <= 5_000_000, let pipeline = blueprintPipelines?.geometry.surface,
            let target = presentationTexture(.bgra8Unorm, view, storage: .private, samples: Self.coverageSamples),
            let depth = presentationTexture(.depth32Float, view, storage: .private, samples: Self.coverageSamples) {
            (target, depth, pipeline)
        } else { nil }
        guard let depth = multisample?.depth ?? presentationTexture(.depth32Float, view, storage: .private) else {
            throw Failure.allocation
        }
        let pass = Self.presentationPass(color: multisample?.color ?? color, depth: depth,
                                         resolvingTo: multisample == nil ? nil : color)
        try drawPresentation(surfaces, on: command, pass: pass, matrix: transform, eye: SIMD3<Float>(view.towardViewer),
                             origins: origins, pipeline: multisample?.pipeline ?? geometryPipelines.surface)
        var winners: MTLBuffer?, ownership: MTLTexture?
        if includesAnchors {
            guard let owners = presentationTexture(.bgra8Unorm, view, storage: .shared, readable: true),
                  let ownerDepth = multisample == nil ? depth : presentationTexture(.depth32Float, view, storage: .private) else {
                throw Failure.allocation
            }
            try drawPresentation(surfaces, on: command, pass: Self.presentationPass(color: owners, depth: ownerDepth),
                                 matrix: transform, eye: SIMD3<Float>(view.towardViewer), origins: origins,
                                 pipeline: geometryPipelines.surface, picking: true)
            winners = reduceOwners(owners, count: bodies.count, on: command)
            if winners == nil { ownership = owners }
        }
        try await submit(command, failure: .presentation)
        let image = try Self.rasterImage(from: color)
        let anchors: [SIMD2<Double>?]
        if let winners {
            anchors = Self.decodeAnchors(winners, count: bodies.count, view: view, bounds: bounds)
        } else if let ownership {
            let pixels = Self.textureBytes(ownership), count = bodies.count
            let scan = Task.detached(priority: .userInitiated) {
                try Self.presentationAnchors(pixels, width: view.width, height: view.height, bounds: bounds, count: count)
            }
            anchors = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
        } else {
            anchors = Array(repeating: nil, count: bodies.count)
        }
        try Task.checkCancellation()
        return PresentationImage(image: image, bounds: bounds, visibleAnchors: anchors)
    }

    private func submit(_ command: MTLCommandBuffer, failure: Failure) async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            command.addCompletedHandler { _ in continuation.resume() }
            command.commit()
        }
        try Task.checkCancellation()
        guard command.status == .completed else { throw command.error ?? failure }
    }

    typealias PathPreview = @MainActor (Int, CGImage) -> Void
    func materialSwatches(_ presets: [BodyAppearancePreset]) async throws -> [BodyAppearancePreset: CGImage] {
        let pipeline = try programs.render("blueprintContourVertex", "studioSwatchFragment")
        let lighting = StudioSettings.Preset.gallery.settings.lighting
        guard let command = queue.makeCommandBuffer() else { throw Failure.allocation }
        var targets = [BodyAppearancePreset: MTLTexture]()
        for preset in presets {
            guard let finish = SurfaceFinish(preset),
                  let target = makeTexture(.bgra8Unorm, width: 128, height: 128),
                  command.drawScreen(pipeline, into: target, bind: { encoder in
                      let style = SurfaceStyle(tint: SIMD4(finish.color, -1), response: finish.response, optical: finish.optical)
                      encoder.fragmentValue(style, at: 0)
                      encoder.fragmentValue(SIMD4<Float>.zero, at: 1)
                      encoder.fragmentValue(SIMD4<Float>(0, -1, 0, 0), at: 2)
                      encoder.fragmentValue(lighting, at: 3)
                  }) else { continue }
            targets[preset] = target
        }
        try await submit(command, failure: .viewportImage)
        return try targets.mapValues { try Self.rasterImage(from: $0) }
    }

    // One reusable sample and linear running mean per active viewport. The drawable stays
    // framebuffer-only. The compute and display passes share the renderer's ordered queue.
    private var refinement: (sample: MTLTexture, mean: MTLTexture)?
    private lazy var refinePipeline = programs.compute("refineStudioPass")
    private lazy var displayMean = try? programs.render("blueprintContourVertex", "studioMeanFragment")

    func beginRefining(_ pass: MTLRenderPassDescriptor) -> MTLTexture? {
        guard let output = pass.colorAttachments[0].texture, output.sampleCount == 1,
              output.pixelFormat == .bgra8Unorm, refinePipeline != nil, displayMean != nil else { return nil }
        let w = output.width, h = output.height
        if refinement?.sample.width != w || refinement?.sample.height != h {
            refinement = nil
            guard let sample = makeTexture(.bgra8Unorm, width: w, height: h, storage: .private, usage: [.shaderRead, .renderTarget]),
                  let mean = makeTexture(.rgba16Float, width: w, height: h, storage: .private, usage: [.shaderRead, .shaderWrite])
            else { return nil }
            refinement = (sample, mean)
        }
        pass.colorAttachments[0].texture = refinement?.sample
        return output
    }

    func discardRefinement() { refinement = nil }

    func refine(_ index: Int, on command: MTLCommandBuffer, into output: MTLTexture) -> Bool {
        guard let refinement, let pipeline = refinePipeline, let displayMean,
              let compute = command.makeComputeCommandEncoder() else { return false }
        var pass = UInt32(index)
        compute.setComputePipelineState(pipeline)
        compute.setTexture(refinement.sample, index: 0)
        compute.setTexture(refinement.mean, index: 1)
        compute.setBytes(&pass, length: MemoryLayout<UInt32>.stride, index: 0)
        let w = pipeline.threadExecutionWidth
        compute.dispatchThreads(MTLSize(width: output.width, height: output.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: min(8, pipeline.maxTotalThreadsPerThreadgroup / w), depth: 1))
        compute.endEncoding()
        return command.drawScreen(displayMean, into: output) { $0.setFragmentTexture(refinement.mean, index: 0) }
    }

    private lazy var integratePipeline = programs.compute("accumulateStudioPass")

    // A movie can submit its next frame while the previous one is being
    // encoded. Each frame owns its color texture. The ordered Metal queue can
    // reuse the private depth attachment after the preceding pass has read it.
    private var movieDepth: MTLTexture?
    typealias PendingImage = @MainActor @Sendable () async throws -> CGImage

    func enqueueMovieFrame(camera: Camera, section: ViewportSection?, clearColor: MTLClearColor,
                           studio: StudioSettings?) throws -> PendingImage {
        let width = 1920, height = 1080
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = .renderTarget
        if movieDepth == nil {
            movieDepth = makeTexture(.depth32Float, width: width, height: height, storage: .private, usage: [.renderTarget, .shaderRead])
        }
        guard let depth = movieDepth, let target = captureTarget(descriptor),
              let command = queue.makeCommandBuffer() else { throw Failure.allocation }
        let pass = Self.presentationPass(color: target, depth: depth)
        pass.colorAttachments[0].clearColor = clearColor
        guard encode(on: command, pass: pass, camera: camera, aspect: Float(width) / Float(height),
                     section: section, light: bodyAppearance.light, studio: studio) else {
            throw studio?.rayTracing == true ? Failure.rayTracing : Failure.viewportImage
        }
        let capture = CompletedCapture(target)
        let (completion, signal) = AsyncThrowingStream<Void, Error>.makeStream()
        command.addCompletedHandler { buffer in
            if buffer.status == .completed { signal.finish() }
            else { signal.finish(throwing: buffer.error ?? Failure.viewportImage) }
        }
        command.commit()
        return {
            for try await _ in completion {}
            try Task.checkCancellation()
            return try capture.image()
        }
    }

    func captureViewport(width: Int, height: Int, camera: Camera, framing: CaptureFraming?,
                         blueprintSplit: Double?, section: ViewportSection?, clearColor: MTLClearColor,
                         contourWidth: Int, studio: StudioSettings? = nil, navigating: Bool = false, preview: PathPreview? = nil) async throws -> CGImage {
        try Task.checkCancellation()
        let samples = studio?.rayTracing == true && studio?.inspectingSurface == false && blueprintSplit == nil ? (studio?.pathSamples ?? 0) : 0
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = samples > 1 ? .shaderWrite : .renderTarget
        guard let color = preview == nil ? captureTarget(descriptor) : device.makeTexture(descriptor: descriptor) else {
            throw Failure.allocation
        }
        let target: MTLTexture
        let average: MTLTexture?
        if samples > 1 {
            guard let scratch = makeTexture(.bgra8Unorm, width: width, height: height, storage: .private, usage: [.renderTarget, .shaderRead]),
                  let mean = makeTexture(.rgba16Float, width: width, height: height, storage: .private, usage: [.shaderRead, .shaderWrite]) else {
                throw Failure.allocation
            }
            target = scratch; average = mean
        } else { target = color; average = nil }
        guard let depth = makeTexture(.depth32Float, width: width, height: height, storage: .private, usage: [.renderTarget, .shaderRead]) else {
            throw Failure.allocation
        }
        for index in 1...max(1, samples) {
            guard let command = queue.makeCommandBuffer() else { throw Failure.allocation }
            let pass = Self.presentationPass(color: target, depth: depth)
            pass.colorAttachments[0].clearColor = clearColor
            var settings = studio; settings?.pathPass = samples > 0 ? index : 0
            guard encode(on: command, pass: pass, camera: camera, aspect: Float(width) / Float(height),
                         blueprintSplit: blueprintSplit, section: section, light: bodyAppearance.light,
                         contourWidth: contourWidth, framing: framing,
                         allowsBlueprintMultisampling: width * height <= 5_000_000, studio: settings, navigating: navigating) else {
                throw settings?.rayTracing == true && settings?.inspectingSurface != true ? Failure.rayTracing : Failure.viewportImage
            }
            let showProof = preview != nil && index < samples && (index == 1 || index.isMultiple(of: 4))
            if let average {
                guard let pipeline = integratePipeline, let compute = command.makeComputeCommandEncoder() else { throw Failure.rayTracing }
                var progress = SIMD2(UInt32(index), UInt32(showProof ? index : samples))
                compute.setComputePipelineState(pipeline)
                compute.setTexture(target, index: 0); compute.setTexture(average, index: 1); compute.setTexture(color, index: 2)
                compute.setBytes(&progress, length: MemoryLayout.size(ofValue: progress), index: 0)
                let w = pipeline.threadExecutionWidth
                compute.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: w, height: min(8, pipeline.maxTotalThreadsPerThreadgroup / w), depth: 1))
                compute.endEncoding()
            }
            try await submit(command, failure: .viewportImage)
            if showProof, let preview { preview(index, try Self.rasterImage(from: color, failure: .viewportImage)) }
        }
        if color.buffer != nil { return try Self.rasterImage(from: color, failure: .viewportImage) }
        let capture = CompletedCapture(color)
        let readback = Task.detached(priority: .userInitiated) { try Task.checkCancellation(); return try capture.image() }
        return try await withTaskCancellationHandler { try await readback.value } onCancel: { readback.cancel() }
    }

    private static func isFinite(_ p: SIMD3<Double>) -> Bool { p.x.isFinite && p.y.isFinite && p.z.isFinite }

    private func presentationTexture(_ format: MTLPixelFormat, _ view: PresentationView, storage: MTLStorageMode,
                                     samples: Int = 1, readable: Bool = false) -> MTLTexture? {
        let mode: MTLStorageMode = storage == .private && device.supportsFamily(.apple1) ? .memoryless : storage
        let usage: MTLTextureUsage = readable ? [.renderTarget, .shaderRead] : .renderTarget
        if storage == .shared && !readable {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: view.width, height: view.height, mipmapped: false)
            d.storageMode = mode; d.usage = usage
            if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
            return captureTarget(d)
        }
        return makeTexture(format, width: view.width, height: view.height, storage: mode, usage: usage, samples: samples)
    }

    private static func presentationPass(color: MTLTexture, depth: MTLTexture,
                                         resolvingTo resolved: MTLTexture? = nil) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        let c = pass.colorAttachments[0]!
        c.texture = color; c.resolveTexture = resolved; c.loadAction = .clear
        c.storeAction = resolved == nil ? .store : .multisampleResolve; c.clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare; pass.depthAttachment.clearDepth = 1
        return pass
    }

    private func drawPresentation(_ surfaces: [PresentationSurface], on command: MTLCommandBuffer,
                                  pass: MTLRenderPassDescriptor, matrix: simd_float4x4, eye: SIMD3<Float>,
                                  origins: MTLBuffer, pipeline: MTLRenderPipelineState, picking: Bool = false) throws {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw Failure.presentation }
        defer { encoder.endEncoding() }
        encoder.vertexValue(matrix, at: 1); encoder.setVertexBuffer(origins, offset: 0, index: 2)
        encoder.vertexValue(Float.zero, at: 4); Self.setVertexRotation(.zero, on: encoder)
        encoder.fragmentValue(SIMD4<Float>.zero, at: 1); encoder.fragmentValue(SIMD4(eye, 0), at: 2)
        encoder.fragmentValue(StudioSettings.Lighting(), at: 3)
        encoder.setRenderPipelineState(pipeline); encoder.setDepthStencilState(faceDepth)
        for (index, surface) in surfaces.enumerated() {
            let id = index + 1
            let tint = picking ? SIMD4(Float(id & 255) / 255, Float(id >> 8) / 255, 0, 1) : SIMD4(surface.color, -1)
            encoder.setVertexBuffer(surface.mesh.vertices, offset: 0, index: 0)
            encoder.vertexValue(surface.originStart, at: 3)
            encoder.fragmentValue(SurfaceStyle(tint: tint, response: SIMD4(0.42, 0.52, 0.16, 0)), at: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: surface.mesh.indexCount, indexType: .uint32,
                                          indexBuffer: surface.mesh.indices, indexBufferOffset: 0)
        }
    }

    private func captureTarget(_ descriptor: MTLTextureDescriptor) -> MTLTexture? {
        let row = descriptor.width * 4, alignment = device.minimumLinearTextureAlignment(for: descriptor.pixelFormat)
        if device.hasUnifiedMemory, alignment > 0, row.isMultiple(of: alignment),
           let buffer = device.makeBuffer(length: row * descriptor.height, options: .storageModeShared),
           let target = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: row) { return target }
        return device.makeTexture(descriptor: descriptor)
    }

    private struct CompletedCapture: @unchecked Sendable {
        private let texture: MTLTexture
        init(_ texture: MTLTexture) { self.texture = texture }
        nonisolated func image() throws -> CGImage { try ViewportRenderer.rasterImage(from: texture, failure: .viewportImage) }
    }

    private nonisolated static func imageProvider(_ texture: MTLTexture) -> CGDataProvider? {
        if let buffer = texture.buffer, texture.bufferOffset == 0, texture.bufferBytesPerRow == texture.width * 4 {
            let owner = Unmanaged.passRetained(buffer as AnyObject)
            if let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: buffer.contents(),
                                             size: texture.bufferBytesPerRow * texture.height,
                                             releaseData: { info, _, _ in if let info { Unmanaged<AnyObject>.fromOpaque(info).release() } }) {
                return provider
            }
            owner.release()
        }
        return CGDataProvider(data: textureBytes(texture) as CFData)
    }

    private nonisolated static func rasterImage(from texture: MTLTexture, failure: Failure = .presentation) throws -> CGImage {
        let bitmap = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = imageProvider(texture),
              let image = CGImage(width: texture.width, height: texture.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: texture.width * 4, space: space, bitmapInfo: bitmap, provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw failure }
        return image
    }

    private nonisolated static func textureBytes(_ texture: MTLTexture) -> Data {
        let rowBytes = texture.width * 4
        var data = Data(count: rowBytes * texture.height)
        data.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: rowBytes,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return data
    }

    private lazy var anchorPipeline: MTLComputePipelineState? = programs.compute("presentationAnchors")
    var allowsGPUAnchors = true
    private(set) var gpuAnchorPassCount = 0

    private func reduceOwners(_ owners: MTLTexture, count: Int, on command: MTLCommandBuffer) -> MTLBuffer? {
        guard allowsGPUAnchors, let pipeline = anchorPipeline,
              let buffer = device.makeBuffer(length: count * MemoryLayout<UInt32>.stride, options: .storageModeShared),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        buffer.contents().initializeMemory(as: UInt32.self, repeating: 0, count: count)
        var limit = UInt32(count)
        encoder.label = "Presentation leader visibility"
        encoder.setComputePipelineState(pipeline); encoder.setTexture(owners, index: 0)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBytes(&limit, length: MemoryLayout<UInt32>.stride, index: 1)
        let w = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: owners.width, height: owners.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: w, height: min(8, pipeline.maxTotalThreadsPerThreadgroup / w), depth: 1))
        encoder.endEncoding()
        gpuAnchorPassCount += 1
        return buffer
    }

    private static func decodeAnchors(_ buffer: MTLBuffer, count: Int, view: PresentationView, bounds: CGRect) -> [SIMD2<Double>?] {
        let keys = buffer.contents().assumingMemoryBound(to: UInt32.self)
        return (0..<count).map { i in
            let key = Int(keys[i])
            guard key != 0 else { return nil }
            let rank = 4095 - (key & 4095)
            let y = view.height / 2 + (rank.isMultiple(of: 2) ? rank / 2 : -(rank + 1) / 2)
            return anchorPixel(SIMD2((key >> 12) & 4095, y), width: view.width, height: view.height, bounds: bounds)
        }
    }

    private nonisolated static func anchorPixel(_ pixel: SIMD2<Int>, width: Int, height: Int, bounds: CGRect) -> SIMD2<Double> {
        SIMD2(Double(bounds.minX) + (Double(pixel.x) + 0.5) / Double(width) * Double(bounds.width),
              Double(bounds.maxY) - (Double(pixel.y) + 0.5) / Double(height) * Double(bounds.height))
    }

    private nonisolated static func presentationAnchors(_ pixels: Data, width: Int, height: Int, bounds: CGRect,
                                                        count: Int) throws -> [SIMD2<Double>?] {
        try pixels.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [SIMD2<Double>?] in
            var edges = Array<SIMD2<Int>?>(repeating: nil, count: count), interiors = edges
            func identifier(at offset: Int) -> Int { Int(bytes[offset + 2]) | (Int(bytes[offset + 1]) << 8) }
            func isFartherRight(_ point: SIMD2<Int>, than prior: SIMD2<Int>?) -> Bool {
                guard let prior else { return true }
                return point.x > prior.x || (point.x == prior.x && abs(point.y - height / 2) < abs(prior.y - height / 2))
            }
            for y in 0..<height {
                if y.isMultiple(of: 64) { try Task.checkCancellation() }
                for x in 0..<width {
                    let offset = (y * width + x) * 4, id = identifier(at: offset)
                    guard id > 0, id <= count else { continue }
                    let index = id - 1, point = SIMD2(x, y)
                    if isFartherRight(point, than: edges[index]) { edges[index] = point }
                    if x > 0, x < width - 1, isFartherRight(point, than: interiors[index]),
                       identifier(at: offset - 4) == id, identifier(at: offset + 4) == id { interiors[index] = point }
                }
            }
            return zip(interiors, edges).map { inside, edge in
                (inside ?? edge).map { anchorPixel($0, width: width, height: height, bounds: bounds) }
            }
        }
    }

    func setMeshes(_ meshes: [DisplayMesh], colors: [SIMD3<Float>?] = [], light: Bool = false, isolationBudget: Int = 0) throws {
        // Movie frames often change just the camera or pose. Occurrence IDs include
        // placement, unlike buffer IDs shared by translated copies.
        if !meshes.isEmpty, !usesVertexColor, isolationBudget == 0,
           meshCache.count == activeBufferCount, meshes.count == activeBodies.count,
           meshes.indices.allSatisfy({ i in
               meshes[i].id == activeBodies[i].id &&
                   activeBodies[i].color == (colors.indices.contains(i) ? colors[i] : nil)
           }) {
            selectedFaces = [:]
            if hasNavigationMeshes { clearNavigationMeshes() }
            if !bodyOffsets.isEmpty || !bodyRotations.isEmpty {
                bodyRotations = [:]
                writeBodyOrigins(using: [])
            }
            return
        }

        // Commit the new draw list only after every upload succeeds. On failure
        // release incomplete uploads and keep the visible pose and selection intact.
        var built: [ActiveBody] = []; built.reserveCapacity(meshes.count)
        do {
            try prepareUploads(meshes)
            for (index, mesh) in meshes.enumerated() {
                let cached = try cachedMesh(for: mesh)
                built.append(ActiveBody(id: mesh.id, bufferID: mesh.bufferID, mesh: cached,
                                        color: colors.indices.contains(index) ? colors[index] : nil,
                                        localSurface: (mesh.origin, mesh.vertices)))
            }
        } catch {
            let keep = comparisonBuffers.union(activeBodies.lazy.map(\.bufferID))
            meshCache = meshCache.filter { keep.contains($0.key) }
            throw error
        }
        assemblyBatch = nil; triedBatch = false; clearNavigationMeshes()
        usesVertexColor = false; selectedFaces = [:]; bodyRotations = [:]
        var retained = Set(meshes.lazy.map(\.bufferID))
        activeBufferCount = retained.count
        retained.formUnion(comparisonBuffers)
        if isolationBudget > 0 && !meshes.isEmpty {
            var remaining = isolationBudget, slots = 256
            for (id, upload) in meshCache where !retained.contains(id) {
                if slots == 0 || remaining == 0 { break }
                let bytes = upload.mesh.allocatedBytes
                guard bytes <= remaining else { continue }
                remaining -= bytes; slots -= 1; retained.insert(id)
            }
        }
        if retained.count < meshCache.count { meshCache = meshCache.filter { retained.contains($0.key) } }
        activeBodies = built
        writeBodyOrigins(using: [])
    }

    func clearNavigationMeshes() {
        navigationBodies = []; navigationOrigins = []; navigationTriangleCount = 0
        navigationBatch = nil; triedNavigationBatch = false; navigationStationary = Stationary()
    }

    func prepareNavigationMeshes(_ replacements: [UUID: NavigationMesh]) async {
        guard !replacements.isEmpty else { return }
        let sources = activeBodies.map(\.id)
        let reduced = await Self.navigationBuffers(replacements, device: device)
        guard !Task.isCancelled, !reduced.isEmpty, sources == activeBodies.map(\.id) else { return }
        clearNavigationMeshes()
        var changed = false
        for body in activeBodies {
            var draw = body
            if let mesh = reduced[body.bufferID], let replacement = replacements[body.bufferID],
               let origin = body.localSurface?.origin, mesh.indexCount < body.mesh.indexCount {
                draw = ActiveBody(id: body.id, bufferID: replacement.mesh.bufferID,
                                  mesh: mesh.placed(at: origin - replacement.sourceOrigin), color: body.color)
                changed = true
            }
            draw.originOffset = navigationOrigins.count
            navigationOrigins.append(contentsOf: draw.mesh.origins)
            navigationTriangleCount += draw.mesh.indexCount / 3
            navigationBodies.append(draw)
        }
        if !changed { clearNavigationMeshes() }
    }

    @concurrent private nonisolated static func navigationBuffers(_ replacements: [UUID: NavigationMesh],
                                                                  device: MTLDevice) async -> [UUID: CachedMesh] {
        var reduced: [UUID: CachedMesh] = [:], available = 24 * 1024 * 1024
        for (id, replacement) in replacements {
            guard !Task.isCancelled else { return [:] }
            guard let mesh = try? buildMesh(replacement.mesh, device: device), mesh.allocatedBytes <= available else { continue }
            available -= mesh.allocatedBytes
            reduced[id] = mesh.placed(at: replacement.mesh.origin)
        }
        return reduced
    }

    private func swapNavigationBuffers() {
        swap(&assemblyBatch, &navigationBatch)
        swap(&triedBatch, &triedNavigationBatch)
        swap(&stationary, &navigationStationary)
        swap(&activeBodies, &navigationBodies)
        swap(&origins[OriginBatch.bodies.rawValue], &navigationOrigins)
    }

    func setBodyOffsets(_ offsets: [SIMD3<Double>]) { setBodyTransforms(offsets: offsets, rotations: bodyRotations) }

    func setBodyRotation(_ rotation: BodyRotation?, for index: Int?) {
        let rotations: [Int: BodyRotation] = if let index, let rotation, rotation.angle != 0 { [index: rotation] } else { [:] }
        setBodyTransforms(offsets: bodyOffsets, rotations: rotations)
    }

    func setBodyTransforms(offsets: [SIMD3<Double>], rotations: [Int: BodyRotation]) {
        let offsets = offsets.contains { $0 != .zero } ? offsets : []
        guard offsets != bodyOffsets || rotations != bodyRotations else { return }
        // Moving a part leaves the rest of the assembly in place. Patch only
        // its origin cells when no other body shares them. Shared precision
        // grids still take the general path to preserve the other instances.
        if independentOrigins, allowsStationaryReuse {
            traceGeometry = nil
            for i in activeBodies.indices {
                let old = bodyOffsets.indices.contains(i) ? bodyOffsets[i] : .zero
                let new = offsets.indices.contains(i) ? offsets[i] : .zero
                guard old != new || bodyRotations[i] != rotations[i] else { continue }
                rotatedBounds[i] = nil
                let body = activeBodies[i], turn = rotations[i]
                let q = turn?.quaternion
                for (cell, point) in body.mesh.origins.enumerated() {
                    let moved: SIMD3<Double>
                    if let q, let turn { moved = turn.pivot + q.act(point - turn.pivot) }
                    else { moved = point }
                    origins[OriginBatch.bodies.rawValue][body.originOffset + cell] = moved + new
                }
            }
            bodyOffsets = offsets
            bodyRotations = rotations
        } else {
            bodyRotations = rotations
            writeBodyOrigins(using: offsets)
        }
    }

    private func writeBodyOrigins(using offsets: [SIMD3<Double>]) {
        stationary = Stationary()
        traceGeometry = nil; rotatedBounds.removeAll(keepingCapacity: true); bodyOffsets = offsets
        var bodyOrigins: [SIMD3<Double>] = []; bodyOrigins.reserveCapacity(activeBodies.count)
        var originOffsets: [BodyOriginKey: Int] = [:]
        independentOrigins = true
        for index in activeBodies.indices {
            let body = activeBodies[index]
            let translation = offsets.indices.contains(index) ? offsets[index] : .zero
            let rotation = bodyRotations[index]
            // A single origin needs less space than its hash-table entry. Retain
            // deduplication for large precision grids that span multiple cells.
            if rotation == nil, body.mesh.origins.count == 1 {
                activeBodies[index].originOffset = bodyOrigins.count
                bodyOrigins.append(body.mesh.origins[0] + translation)
                continue
            }
            let key = BodyOriginKey(meshID: body.id, translation: translation, rotation: rotation)
            if originOffsets[key] != nil { independentOrigins = false }
            activeBodies[index].originOffset = originOffsets[key] ?? {
                let start = bodyOrigins.count; originOffsets[key] = start
                if let rotation {
                    let q = rotation.quaternion
                    bodyOrigins.append(contentsOf: body.mesh.origins.lazy.map { rotation.pivot + q.act($0 - rotation.pivot) + translation })
                } else if translation == .zero { bodyOrigins.append(contentsOf: body.mesh.origins) }
                else { bodyOrigins.append(contentsOf: body.mesh.origins.lazy.map { $0 + translation }) }
                return start
            }()
        }
        origins[OriginBatch.bodies.rawValue] = bodyOrigins
    }

    // Build only cold buffers in parallel. Instances with different origins share
    // their local vertices. Cache ownership, placement and draw order stay serial.
    private func prepareUploads(_ meshes: some Collection<DisplayMesh>) throws {
        guard meshes.count >= 32 else { return }
        var seen = Set<UUID>()
        let cold = meshes.filter { mesh in
            let id = mesh.bufferID
            return meshCache[id] == nil && seen.insert(id).inserted && Self.liveUploads[id]?.upload == nil
        }
        guard cold.count >= 16 else { return }
        let device = self.device
        let results = OSAllocatedUnfairLock(initialState: [UUID: Result<Upload, Error>](minimumCapacity: cold.count))
        DispatchQueue.concurrentPerform(iterations: cold.count) { i in
            let mesh = cold[i]
            let built = Result { try Upload(Self.buildMesh(mesh, device: device)) }
            results.withLock { $0[mesh.bufferID] = built }
        }
        let built = results.withLock { $0 }
        for mesh in cold {
            guard let result = built[mesh.bufferID] else { throw Failure.allocation }
            meshCache[mesh.bufferID] = remember(try result.get(), id: mesh.bufferID)
        }
    }

    private func remember(_ upload: Upload, id: UUID) -> Upload {
        if Self.liveUploads.count >= Self.nextSweep {
            Self.liveUploads = Self.liveUploads.filter { $0.value.upload != nil }
            Self.nextSweep = max(1024, Self.liveUploads.count * 2)
        }
        Self.liveUploads[id] = SharedUpload(upload: upload)
        meshBuildCount += 1
        return upload
    }

    private func cachedMesh(for mesh: DisplayMesh) throws -> CachedMesh {
        let id = mesh.bufferID
        if let local = meshCache[id] { return local.mesh.placed(at: mesh.origin) }
        let upload: Upload
        if let live = Self.liveUploads[id]?.upload, live.mesh.vertices.device === device {
            upload = live
        } else {
            upload = try remember(Upload(Self.buildMesh(mesh, device: device)), id: id)
        }
        meshCache[id] = upload
        return upload.mesh.placed(at: mesh.origin)
    }

    private nonisolated static func buildMesh(_ mesh: DisplayMesh, device: MTLDevice) throws -> CachedMesh {
        guard !mesh.vertices.isEmpty,
              let vertexBuffer = device.makeBuffer(length: mesh.vertices.count * MemoryLayout<Vertex>.stride, options: .storageModeShared),
              let indexBuffer = Self.buffer(device, values: mesh.indices) else { throw Failure.allocation }
        let surface = vertexBuffer.contents().bindMemory(to: Vertex.self, capacity: mesh.vertices.count)
        var grid = GridOrigins(), wire: [Vertex] = [], tangentWire: [Vertex] = []
        wire.reserveCapacity(mesh.edgePoints.count * 2)
        var minimum = SIMD3<Double>(repeating: .infinity), maximum = -minimum
        for (i, vertex) in mesh.vertices.enumerated() {
            surface.advanced(by: i).initialize(to: grid.vertex(vertex.position, relativeTo: .zero,
                                                               normal: vertex.normal, color: SIMD3<Float>(vertex.position)))
            minimum = simd_min(minimum, vertex.position); maximum = simd_max(maximum, vertex.position)
        }
        let shadowBounds = StudioGroundShadow.Bounds(minimum: minimum, maximum: maximum)
        for edge in mesh.edges where edge.role != .seam {
            if edge.displayIndices.count < 2 {
                for point in mesh.edgePoints[edge.points] { minimum = simd_min(minimum, point); maximum = simd_max(maximum, point) }
            }
            mesh.forEachDisplaySegment(of: edge) { a, b in
                let first = grid.vertex(a, relativeTo: .zero, color: .zero), second = grid.vertex(b, relativeTo: .zero, color: .zero)
                if edge.role == .feature { wire.append(first); wire.append(second) }
                else { tangentWire.append(first); tangentWire.append(second) }
            }
        }
        return CachedMesh(
            vertices: vertexBuffer, indices: indexBuffer, indexCount: mesh.indices.count,
            edges: try makeOverlay(wire, primitive: .line, device: device),
            tangentEdges: try makeOverlay(tangentWire, primitive: .line, device: device),
            origins: grid.origins, faces: Self.faceRanges(mesh.faceKeys), shadowBounds: shadowBounds,
            drawSphere: SIMD4((minimum + maximum) / 2, simd_length(maximum - minimum) / 2),
            turnedAxis: Self.turningAxis(size: maximum - minimum)
        )
    }

    private nonisolated static func faceRanges(_ keys: [UInt32]) -> [UInt32: [Range<Int>]] {
        guard let first = keys.first else { return [:] }
        var result: [UInt32: [Range<Int>]] = [:], key = first, lower = 0
        for (index, next) in keys.enumerated() where next != key {
            let upper = index * 3
            result[key, default: []].append(lower..<upper); key = next; lower = upper
        }
        result[key, default: []].append(lower..<(keys.count * 3))
        return result
    }

    func setOrbitFixture(_ fixture: OrbitFixture) throws {
        guard let vertices = Self.buffer(device, values: fixture.vertices),
              let indices = Self.buffer(device, values: fixture.indices) else { throw Failure.allocation }
        let cached = CachedMesh(vertices: vertices, indices: indices, indexCount: fixture.indices.count,
                                edges: nil, tangentEdges: nil, origins: [.zero], faces: [:])
        assemblyBatch = nil; triedBatch = false; clearNavigationMeshes()
        activeBodies = [ActiveBody(id: UUID(), bufferID: UUID(), mesh: cached, color: nil)]
        meshCache = [:]; activeBufferCount = 0; usesVertexColor = true; selectedFaces = [:]; bodyRotations = [:]
        writeBodyOrigins(using: [])
    }

    func setSketchPaths(_ paths: [ViewportSketchPath], profile: CADID? = nil, axis: CADID? = nil,
                        invalid: Set<String> = [], invalidSketch: CADID? = nil,
                        sweepPath: Set<ViewportSketchPath.Reference> = [],
                        selectedContours: Set<ViewportSketchPath.Reference> = [],
                        pickableContours: Set<ViewportSketchPath.Reference> = [],
                        measuredPoints: Set<ViewportSketchPath.Reference> = [],
                        loftSectionOutline: (sketch: CADID, invalid: Bool)? = nil,
                        layout: [ViewportSketchPath] = [], light: Bool = false) throws {
        let colors = bodyAppearance.interactionColors
        let color = colors?.accent ?? (light ? SIMD3(0.15, 0.39, 0.92) : SIMD3(0.22, 0.74, 0.97))
        let selected = colors?.ink ?? (light ? SIMD3(0.04, 0.20, 0.69) : SIMD3(0.67, 0.94, 1))
        let construction = colors?.alternate ?? (light ? SIMD3(0.58, 0.31, 0.08) : SIMD3(0.76, 0.53, 0.21))
        let activeAxis = colors.map { simd_mix($0.alternate, $0.ink, SIMD3(repeating: 0.4)) }
            ?? (light ? SIMD3(0.44, 0.20, 0.02) : SIMD3(1, 0.79, 0.37))
        let error = light ? SIMD3<Float>(0.78, 0.06, 0.21) : SIMD3<Float>(0.99, 0.34, 0.46)
        var lines: [Vertex] = [], diagnostics: [Vertex] = [], grid = GridOrigins()
        func append(_ path: ViewportSketchPath, tint: SIMD3<Float>, into vertices: inout [Vertex]) {
            for span in path.spans {
                guard let origin = span.first else { continue }
                for (start, end) in zip(span, span.dropFirst()) {
                    vertices.append(grid.vertex(start - origin, relativeTo: origin, color: tint))
                    vertices.append(grid.vertex(end - origin, relativeTo: origin, color: tint))
                }
            }
        }
        for path in layout { append(path, tint: path.reference.isAxis ? construction : activeAxis, into: &diagnostics) }
        for path in paths {
            let item = path.reference
            if path.isPoint, measuredPoints.contains(item) { append(path, tint: activeAxis, into: &lines) }
            else if let loftSectionOutline, item.profile == loftSectionOutline.sketch {
                append(path, tint: loftSectionOutline.invalid ? error : color, into: &diagnostics)
            } else if (invalidSketch == nil || invalidSketch == item.profile) && invalid.contains(item.entity.description) {
                append(path, tint: error, into: &diagnostics)
            } else if sweepPath.contains(item) || selectedContours.contains(item) { append(path, tint: activeAxis, into: &diagnostics) }
            else if pickableContours.contains(item) { append(path, tint: color, into: &diagnostics) }
            else {
                let tint = item.isAxis ? (item.entity == axis ? activeAxis : construction) : (item.profile == profile ? selected : color)
                append(path, tint: tint, into: &lines)
            }
        }
        sketchLines = try makeOverlay(lines, primitive: .line)
        profileDiagnostic = try makeOverlay(diagnostics, primitive: .line)
        origins[OriginBatch.sketches.rawValue] = grid.origins
    }

    func setSelection(_ picks: [SceneDocument.Pick], in bodies: [EvaluatedBody], light: Bool, increasedContrast: Bool,
                      inspectedEdge: SceneDocument.Pick? = nil) throws {
        if picks.isEmpty && inspectedEdge == nil {
            selection = []; origins[OriginBatch.selection.rawValue] = []; selectedFaces = [:]; return
        }
        let colors = bodyAppearance.interactionColors
        let tint: SIMD3<Float> = increasedContrast ? (light ? SIMD3(repeating: 0.02) : SIMD3(repeating: 1))
            : colors?.accent ?? (light ? SIMD3(0.09, 0.35, 0.82) : SIMD3(0.23, 0.84, 1))
        let inspectedTint = colors?.alternate ?? (light ? SIMD3(0.54, 0.22, 0.02) : SIMD3(1, 0.76, 0.26))
        let picked = Dictionary(grouping: picks, by: \.version)
        var faces: [Int: [Range<Int>]] = [:], lines: [Vertex] = [], points: [Vertex] = [], grid = GridOrigins()
        for (index, body) in bodies.enumerated() {
            let matches = picked[body.version] ?? []
            let inspectedOrdinal = inspectedEdge?.version == body.version ? inspectedEdge?.meshOrdinal : nil
            guard !matches.isEmpty || inspectedOrdinal != nil else { continue }
            let mesh = body.scene.mesh
            func ordinals(for kind: SceneDocument.Pick.Kind, references: [UInt32: String]) -> Set<UInt32> {
                let inputs = matches.filter { $0.kind == kind }, keys = Set(inputs.map(\.key))
                let transient = Set(inputs.filter { $0.key.isEmpty }.compactMap(\.meshOrdinal))
                return references.reduce(into: transient) { if keys.contains($1.value) { $0.insert($1.key) } }
            }
            let facesPicked = ordinals(for: .face, references: mesh.faceReferences)
            if activeBodies.indices.contains(index), !facesPicked.isEmpty {
                let ranges = facesPicked.flatMap { activeBodies[index].mesh.faces[$0] ?? [] }
                if !ranges.isEmpty { faces[index] = ranges.sorted { $0.lowerBound < $1.lowerBound } }
            }
            let edgesPicked = ordinals(for: .edge, references: mesh.edgeReferences)
            if !edgesPicked.isEmpty || inspectedOrdinal != nil {
                for edge in mesh.edges where edgesPicked.contains(edge.key) || edge.key == inspectedOrdinal {
                    let edgeTint = edge.key == inspectedOrdinal ? inspectedTint : tint
                    mesh.forEachDisplaySegment(of: edge) { first, second in
                        lines.append(grid.vertex(first, relativeTo: mesh.origin, color: edgeTint))
                        lines.append(grid.vertex(second, relativeTo: mesh.origin, color: edgeTint))
                    }
                }
            }
            let verticesPicked = ordinals(for: .vertex, references: mesh.vertexReferences)
            if !verticesPicked.isEmpty {
                for (cornerIndex, point) in mesh.corners.enumerated() where verticesPicked.contains(UInt32(cornerIndex + 1)) {
                    points.append(grid.vertex(point, relativeTo: mesh.origin, color: tint))
                }
            }
        }
        selection = try [makeOverlay(lines, primitive: .line), makeOverlay(points, primitive: .point)].compactMap { $0 }
        origins[OriginBatch.selection.rawValue] = grid.origins
        selectedFaces = faces; selectionTint = tint
    }

    func setSection(_ section: ViewportSectionGeometry?) throws {
        sectionFill = nil; sectionOutline = nil; sectionGeometryID = nil; sectionRanges = [:]; origins[OriginBatch.section.rawValue] = []
        guard let section else { return }
        var triangles: [Vertex] = [], outlines: [Vertex] = [], grid = GridOrigins()
        triangles.reserveCapacity(section.surfaces.reduce(0) { $0 + $1.mesh.indices.count })
        outlines.reserveCapacity(section.surfaces.reduce(0) { $0 + $1.mesh.edgePoints.count * 2 })
        for surface in section.surfaces {
            let mesh = surface.mesh, fillStart = triangles.count, outlineStart = outlines.count
            for index in mesh.indices {
                triangles.append(grid.vertex(mesh.vertices[Int(index)].position, relativeTo: mesh.origin, color: .zero))
            }
            appendEdgeSegments(of: mesh, color: .zero, into: &outlines, grid: &grid)
            sectionRanges[surface.body] = (fillStart..<triangles.count, outlineStart..<outlines.count)
        }
        sectionFill = try makeOverlay(triangles, primitive: .triangle)
        sectionOutline = try makeOverlay(outlines, primitive: .line)
        origins[OriginBatch.section.rawValue] = grid.origins; sectionGeometryID = section.id
    }

    func setHolePlacementGuide(_ placement: HolePlacementGuide?, light: Bool) {
        let direction = placement?.directionLines ?? []
        // A face pick puts the guide on the theme's selection fill, even in dark mode.
        let color: SIMD3<Float>
        if !selectedFaces.isEmpty, direction.isEmpty {
            let brightness = simd_dot(selectionTint, SIMD3<Float>(0.2126, 0.7152, 0.0722))
            color = brightness >= 0.54 ? SIMD3(0.02, 0.06, 0.12) : SIMD3(1, 0.95, 0.73)
        } else {
            color = light ? SIMD3(0.46, 0.20, 0.03) : SIMD3(1, 0.78, 0.32)
        }
        let orbitColor: SIMD3<Float> = light ? SIMD3(0.54, 0.39, 0.16) : SIMD3(0.73, 0.51, 0.18)
        let referenceColor: SIMD3<Float> = light ? SIMD3(0.07, 0.35, 0.53) : SIMD3(0.39, 0.78, 1)
        let omittedColor: SIMD3<Float> = light ? SIMD3(0.31, 0.36, 0.42) : SIMD3(0.62, 0.68, 0.74)
        let outlines = placement?.lines ?? [], orbit = placement?.orbitLines ?? []
        let reference = placement?.referenceOriginLines ?? [], omitted = placement?.omittedLines ?? []
        guard let origin = outlines.first ?? orbit.first ?? direction.first else {
            holePlacement = nil; origins[OriginBatch.holeGuide.rawValue] = []; return
        }
        var grid = GridOrigins(), vertices: [Vertex] = []
        vertices.reserveCapacity(orbit.count + outlines.count + reference.count + omitted.count + direction.count)
        for (points, tint) in [(orbit, orbitColor), (outlines, color), (reference, referenceColor), (omitted, omittedColor), (direction, referenceColor)] {
            for point in points { vertices.append(grid.vertex(point - origin, relativeTo: origin, color: tint)) }
        }
        holePlacement = try? makeOverlay(vertices, primitive: .line)
        origins[OriginBatch.holeGuide.rawValue] = grid.origins
    }

    func setInterference(_ mesh: DisplayMesh?, light: Bool) {
        interference = nil; origins[OriginBatch.interference.rawValue] = []
        guard let mesh else { return }
        var grid = GridOrigins(), vertices: [Vertex] = []
        vertices.reserveCapacity(mesh.edgePoints.count * 2)
        appendEdgeSegments(of: mesh, color: light ? SIMD3(0.68, 0.08, 0.22) : SIMD3(1, 0.33, 0.47), into: &vertices, grid: &grid)
        interference = try? makeOverlay(vertices, primitive: .line)
        origins[OriginBatch.interference.rawValue] = grid.origins
    }

    func setDatums(_ planes: [ViewportDatum], guide: ViewportPlaneGuide? = nil, light: Bool) {
        var fills: [Vertex] = [], outlines: [Vertex] = [], planeOrigins: [SIMD3<Double>] = [.zero]
        interiorPlane = []
        func appendQuad(_ corners: [SIMD3<Float>], color: SIMD3<Float>, originIndex: Int = 0,
                        fills: inout [Vertex], outlines: inout [Vertex]) {
            fills += [0, 1, 2, 0, 2, 3].map { Vertex(corners[$0], color: color, opacity: 0.18, originIndex: originIndex) }
            outlines += [0, 1, 1, 2, 2, 3, 3, 0].map { Vertex(corners[$0], color: color, opacity: 0.85, originIndex: originIndex) }
        }
        for plane in planes {
            appendQuad(plane.corners, color: plane.tint * (light ? 0.72 : 1), fills: &fills, outlines: &outlines)
        }
        if let guide {
            let color = SIMD3<Float>(0.98, 0.68, 0.28) * (light ? 0.72 : 1), originIndex = planeOrigins.count
            planeOrigins.append(guide.frame.origin)
            var face: [Vertex] = [], border: [Vertex] = []
            appendQuad(guide.cornerOffsets.map { SIMD3<Float>($0) }, color: color, originIndex: originIndex, fills: &face, outlines: &border)
            let size = guide.halfWidth * 0.18
            let x = SIMD3<Float>(guide.frame.xDirection * size), y = SIMD3<Float>(guide.frame.yDirection * size)
            border += [-x, x, -y, y].map { Vertex($0, color: color, originIndex: originIndex) }
            if guide.marksPositiveX {
                let tip = x * 3.5, back = tip - x
                border += [.zero, tip, tip, back + y * 0.5, tip, back - y * 0.5].map { Vertex($0, color: color, originIndex: originIndex) }
            }
            if guide.showsThroughBodies { interiorPlane = datumOverlays(fills: face, outlines: border) }
            else { fills += face; outlines += border }
        }
        origins[OriginBatch.planes.rawValue] = planeOrigins
        datums = datumOverlays(fills: fills, outlines: outlines)
    }

    func setReferenceRepairOverlay(_ overlay: ViewportReferenceRepairOverlay?, light: Bool) {
        referenceRepair = nil; origins[OriginBatch.referenceRepair.rawValue] = []
        guard let overlay else { return }
        var grid = GridOrigins(), vertices: [Vertex] = []
        func append(_ paths: [[SIMD3<Double>]], color: SIMD3<Float>, dashed: Bool) {
            for path in paths {
                guard let origin = path.first, Self.isFinite(origin) else { continue }
                let segments = dashed ? Self.repairDashes(path) : Array(zip(path, path.dropFirst()))
                for (start, end) in segments where start != end && Self.isFinite(start) && Self.isFinite(end) {
                    vertices.append(grid.vertex(start - origin, relativeTo: origin, color: color))
                    vertices.append(grid.vertex(end - origin, relativeTo: origin, color: color))
                }
            }
        }
        append(overlay.replacement, color: ViewportReferenceRepairOverlay.replacementColor(light: light), dashed: false)
        append(overlay.original, color: ViewportReferenceRepairOverlay.originalColor(light: light), dashed: true)
        referenceRepair = try? makeOverlay(vertices, primitive: .line)
        origins[OriginBatch.referenceRepair.rawValue] = grid.origins
    }

    private static func repairDashes(_ path: [SIMD3<Double>]) -> [(SIMD3<Double>, SIMD3<Double>)] {
        let segments = zip(path, path.dropFirst()).compactMap { start, end -> (SIMD3<Double>, SIMD3<Double>, Double)? in
            let delta = end - start, length = simd_length(delta)
            return length.isFinite && length > 0 ? (start, delta, length) : nil
        }
        let count = 8, pitch = segments.reduce(0) { $0 + $1.2 } / Double(count)
        guard pitch.isFinite, pitch > 0 else { return [] }
        var offset = 0.0, dash = 0, dashes: [(SIMD3<Double>, SIMD3<Double>)] = []
        for (start, delta, length) in segments {
            let end = offset + length
            while dash < count {
                let lower = Double(dash) * pitch, upper = lower + 0.60 * pitch
                guard lower < end else { break }
                let a = max(0, (lower - offset) / length), b = min(1, (upper - offset) / length)
                if a < b { dashes.append((start + a * delta, start + b * delta)) }
                guard upper <= end else { break }
                dash += 1
            }
            offset = end
        }
        return dashes
    }

    private func makeOverlay(_ vertices: [Vertex], primitive: MTLPrimitiveType) throws -> Overlay? {
        try Self.makeOverlay(vertices, primitive: primitive, device: device)
    }

    private nonisolated static func makeOverlay(_ vertices: [Vertex], primitive: MTLPrimitiveType, device: MTLDevice) throws -> Overlay? {
        guard !vertices.isEmpty else { return nil }
        guard let buffer = Self.buffer(device, values: vertices) else { throw Failure.allocation }
        return Overlay(buffer: buffer, count: vertices.count, primitive: primitive)
    }

    private func appendEdgeSegments(of mesh: DisplayMesh, color: SIMD3<Float>, into vertices: inout [Vertex], grid: inout GridOrigins) {
        for edge in mesh.edges {
            for index in edge.points.dropLast() {
                vertices.append(grid.vertex(mesh.edgePoints[index], relativeTo: mesh.origin, color: color))
                vertices.append(grid.vertex(mesh.edgePoints[index + 1], relativeTo: mesh.origin, color: color))
            }
        }
    }

    private func datumOverlays(fills: [Vertex], outlines: [Vertex]) -> [Overlay] {
        [(fills, MTLPrimitiveType.triangle), (outlines, .line)].compactMap { try? makeOverlay($0, primitive: $1) }
    }

    static func rotatedExtents(_ vertices: [DisplayMesh.Vertex], matrix: simd_double3x3) -> StudioGroundShadow.Bounds {
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        #if DEBUG
        let bytes = MemoryLayout<DisplayMesh.Vertex>.stride, scalar = MemoryLayout<Double>.stride
        if vertices.count >= 96, let field = MemoryLayout<DisplayMesh.Vertex>.offset(of: \.position),
           field.isMultiple(of: scalar), bytes.isMultiple(of: scalar) {
            let stride = bytes / scalar, capacity = min(vertices.count, 2048)
            withUnsafeTemporaryAllocation(of: Double.self, capacity: capacity) { buffer in
                let values = buffer.baseAddress!
                vertices.withUnsafeBytes { raw in
                    for start in Swift.stride(from: 0, to: vertices.count, by: capacity) {
                        let count = vDSP_Length(min(capacity, vertices.count - start))
                        let x = raw.baseAddress!.advanced(by: start * bytes + field).assumingMemoryBound(to: Double.self)
                        for axis in 0..<3 {
                            var a = matrix.columns.0[axis], b = matrix.columns.1[axis], c = matrix.columns.2[axis]
                            vDSP_vsmulD(x, stride, &a, values, 1, count)
                            vDSP_vsmaD(x + 1, stride, &b, values, 1, values, 1, count)
                            vDSP_vsmaD(x + 2, stride, &c, values, 1, values, 1, count)
                            var minimum = 0.0, maximum = 0.0
                            vDSP_minvD(values, 1, &minimum, count); vDSP_maxvD(values, 1, &maximum, count)
                            low[axis] = min(low[axis], minimum); high[axis] = max(high[axis], maximum)
                        }
                    }
                }
            }
            return .init(minimum: low, maximum: high)
        }
        #endif
        for vertex in vertices {
            let p = matrix * vertex.position
            low = simd_min(low, p); high = simd_max(high, p)
        }
        return .init(minimum: low, maximum: high)
    }

    private func studioBounds(_ index: Int) -> StudioGroundShadow.Bounds? {
        let body = activeBodies[index]
        let offset = bodyOffsets.indices.contains(index) ? bodyOffsets[index] : .zero
        guard let rotation = bodyRotations[index], let surface = body.localSurface, !surface.vertices.isEmpty else {
            return body.mesh.shadowBounds?.translated(by: offset)
        }
        if let bounds = rotatedBounds[index] { return bounds }
        let matrix = simd_double3x3(rotation.quaternion)
        let origin = rotation.pivot + matrix * (surface.origin - rotation.pivot) + offset
        let bounds = Self.rotatedExtents(surface.vertices, matrix: matrix).translated(by: origin)
        rotatedBounds[index] = bounds
        return bounds
    }

    // Share the uploaded triangle buffers, never the mutable pose table. Shadow
    // casters include offscreen geometry. Normals follow the visible draw order.
    private func drawStudioBatch(_ encoder: MTLRenderCommandEncoder, shadowStarts: [UInt32]? = nil,
                                 originBase: UInt32 = 0) -> Bool {
        guard allowsAssemblyBatch, let batch = assemblyBatch, batch.ready,
              let pipeline = shadowStarts == nil ? normalBatchPipeline : shadowBatchPipeline else { return false }
        let order = shadowStarts == nil ? drawIndices : Array(activeBodies.indices)
        guard !order.isEmpty else { return false }
        let count = batch.isInstanced ? order.count : activeBodies.count
        let length = count * MemoryLayout<AssemblyTransform>.stride
        let buffer = shadowStarts == nil ? normalPoseRing.next(device: device, length: length)
                                         : shadowPoseRing.next(device: device, length: length)
        guard let buffer else { return false }
        let poses = buffer.contents().bindMemory(to: AssemblyTransform.self, capacity: count)
        for (slot, index) in order.enumerated() {
            let offset = shadowStarts?[index] ?? (originBase + UInt32(activeBodies[index].originOffset))
            let rotation = bodyRotations[index].map { SIMD4<Float>($0.quaternion.vector) } ?? .zero
            poses[batch.isInstanced ? slot : index] = .init(rotation: rotation, origin: SIMD4(offset, 0, 0, 0))
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 7)
        batch.encode(encoder, bodies: activeBodies, drawIndices: order, wires: false,
                     transparentStart: shadowStarts == nil ? transparentStart : nil)
        return true
    }

    // Find the exact lighting envelope once for all three passes. An interior
    // part cannot change it. Keep its full mesh for rendering and never publish
    // an approximate per-body bound to the glass sort or section filters.
    func lightingBounds() -> StudioGroundShadow.Bounds {
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        for index in activeBodies.indices {
            if let turn = bodyRotations[index], let sphere = activeBodies[index].mesh.drawSphere,
               let surface = activeBodies[index].localSurface {
                let q = turn.quaternion
                let offset = bodyOffsets.indices.contains(index) ? bodyOffsets[index] : .zero
                let center = SIMD3(sphere.x, sphere.y, sphere.z)
                let moved = turn.pivot + q.act(center - turn.pivot) + offset
                let scale = simd_abs(center) + simd_abs(turn.pivot) + simd_abs(offset) + simd_abs(surface.origin)
                let radius = sphere.w + (1 + sphere.w + simd_reduce_max(scale)) * 1e-12
                if abs(simd_length_squared(q.vector) - 1) < 1e-14,
                   simd_reduce_min(simd_min(moved - low, high - moved)) >= radius { continue }
            }
            guard let bounds = studioBounds(index) else { continue }
            low = simd_min(low, bounds.minimum); high = simd_max(high, bounds.maximum)
        }
        return .init(minimum: low, maximum: high)
    }

    private func prepareStudioGroundShadow(section: ViewportSection?, sceneBounds: StudioGroundShadow.Bounds?,
                                           camera: Camera, projection: simd_float4x4,
                                           lighting: StudioSettings.Lighting, on command: MTLCommandBuffer) -> StudioGroundShadow.Receiver? {
        guard !activeBodies.isEmpty, !usesVertexColor, let studioGroundShadow else { return nil }
        var casters = activeBodies.enumerated().compactMap { index, body -> StudioGroundShadow.Caster? in
            guard body.mesh.indexCount > 0, let bounds = sceneBounds ?? studioBounds(index) else { return nil }
            let offset = bodyOffsets.indices.contains(index) ? bodyOffsets[index] : .zero
            return .init(id: body.id, vertices: body.mesh.vertices, indices: body.mesh.indices, count: body.mesh.indexCount,
                         origins: body.mesh.origins, offset: offset, bounds: bounds, rotation: bodyRotations[index])
        }
        if section != nil, let sectionFill, let sectionGeometryID {
            casters.append(.init(id: sectionGeometryID, vertices: sectionFill.buffer, indices: nil, count: sectionFill.count,
                                 origins: origins[OriginBatch.section.rawValue], offset: .zero, bounds: nil))
        }
        let receiver = studioGroundShadow.prepare(casters, section: section, camera: camera, projection: projection,
                                                  lighting: lighting, on: command) { encoder, starts in
            starts.count == activeBodies.count && drawStudioBatch(encoder, shadowStarts: starts)
        }
        studioGroundShadowMaskPassCount = studioGroundShadow.maskPassCount
        return receiver
    }

    private func galleryFrame(relativeTo center: SIMD3<Double>, bounds: StudioGroundShadow.Bounds) -> SIMD4<Float> {
        let low = bounds.minimum, high = bounds.maximum
        let span = high - low, diagonal = simd_length(span)
        guard diagonal.isFinite, diagonal > 0 else { return .zero }
        return SIMD4(SIMD3<Float>((low - center) + span * 0.5), Float(1 / diagonal))
    }

    private func prepareStudioAmbientOcclusion(section: ViewportSection?, sceneBounds: StudioGroundShadow.Bounds?,
                                               camera: Camera, projection: simd_float4x4,
                                               width: Int, height: Int, originStarts: [UInt32], on command: MTLCommandBuffer,
                                               bindOrigins: (MTLRenderCommandEncoder) -> Void) -> StudioAmbientOcclusion.Frame? {
        guard !activeBodies.isEmpty, !usesVertexColor, let studioAmbientOcclusion else { return nil }
        var minimum = SIMD3<Double>(repeating: .infinity), maximum = -minimum
        let bodies = activeBodies.enumerated().map { index, body -> StudioAmbientOcclusion.GeometryKey.Body in
            let offset = bodyOffsets.indices.contains(index) ? bodyOffsets[index] : .zero
            if sceneBounds == nil, let bounds = studioBounds(index), bounds.canCast(in: section) {
                minimum = simd_min(minimum, bounds.minimum); maximum = simd_max(maximum, bounds.maximum)
            }
            return .init(meshID: body.id, offset: offset, rotation: bodyRotations[index])
        }
        let geometry = StudioAmbientOcclusion.GeometryKey(bodies: bodies, section: section, capID: section == nil ? nil : sectionGeometryID)
        let frame = studioAmbientOcclusion.prepare(geometry: geometry, camera: camera, projection: projection,
                                                   bounds: sceneBounds ?? .init(minimum: minimum, maximum: maximum), width: width,
                                                   height: height, on: command) { encoder in
            encoder.vertexValue(projection, at: 1); encoder.vertexValue(Float.zero, at: 4)
            var lastRotation = SIMD4<Float>.zero
            Self.setVertexRotation(lastRotation, on: encoder)
            bindOrigins(encoder)
            encoder.fragmentValue(section.map { SIMD4<Float>($0.equation(relativeTo: camera.center)) } ?? .zero, at: 0)
            encoder.fragmentValue(SIMD4<Float>.zero, at: 1)
            let originStart = originStarts[OriginBatch.bodies.rawValue]
            if section == nil, drawStudioBatch(encoder, originBase: originStart) { return }
            for index in drawIndices {
                let body = activeBodies[index]
                guard body.mesh.indexCount > 0 else { continue }
                let rot = bodyRotations[index].map { SIMD4<Float>($0.quaternion.vector) } ?? .zero
                if rot != lastRotation { Self.setVertexRotation(rot, on: encoder); lastRotation = rot }
                encoder.vertexValue(originStart + UInt32(body.originOffset), at: 3)
                encoder.setVertexBuffer(body.mesh.vertices, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: body.mesh.indexCount, indexType: .uint32,
                                              indexBuffer: body.mesh.indices, indexBufferOffset: 0)
            }
            if let section, let sectionFill {
                if lastRotation != .zero { Self.setVertexRotation(.zero, on: encoder) }
                encoder.fragmentValue(SIMD4<Float>.zero, at: 0)
                encoder.fragmentValue(SIMD4(SIMD3<Float>(section.cutSide), 1), at: 1)
                encoder.vertexValue(originStarts[OriginBatch.section.rawValue], at: 3)
                encoder.setDepthBias(-0.00001, slopeScale: 0, clamp: 0)
                encoder.setVertexBuffer(sectionFill.buffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: sectionFill.count)
            }
        }
        studioAmbientOcclusionPassCount = studioAmbientOcclusion.samplePassCount
        return frame
    }

    private struct TracePipelines {
        let expand: MTLComputePipelineState
        let surface: MTLRenderPipelineState
        let multisampled: MTLRenderPipelineState?

        @MainActor init?(_ programs: ViewportPrograms) {
            guard programs.device.supportsRaytracingFromRender,
                  let expand = programs.compute("studioTraceVertices"),
                  let surface = try? programs.render("viewportVertex", "studioTraceFragment", depth: true) else { return nil }
            let samples = ViewportRenderer.coverageSamples
            multisampled = programs.device.supportsTextureSampleCount(samples)
                ? try? programs.render("viewportVertex", "studioTraceFragment", samples: samples, depth: true) : nil
            self.expand = expand; self.surface = surface
        }
    }

    private struct TraceGeometry { let scene: MTLAccelerationStructure; let vertices: MTLBuffer; let origin: SIMD3<Double> }

    private struct TraceFrame {
        let geometry: TraceGeometry
        var surface: MTLRenderPipelineState
        let materials: MTLBuffer
        let cameraOffset: SIMD4<Float>
    }

    private func buildTraceGeometry(on command: MTLCommandBuffer, expand: MTLComputePipelineState) -> TraceGeometry? {
        let cells = origins[OriginBatch.bodies.rawValue]
        let count = activeBodies.reduce(0) { $0 + $1.mesh.indexCount }
        let stride = MemoryLayout<SIMD4<Float>>.stride * 2
        guard let origin = cells.first, count > 0, count <= min(Int(UInt32.max), device.maxBufferLength / stride),
              let centers = Self.buffer(device, values: cells.map { SIMD4(SIMD3<Float>($0 - origin), 0) }),
              let vertices = device.makeBuffer(length: count * stride, options: .storageModePrivate) else { return nil }
        let triangles = MTLAccelerationStructureTriangleGeometryDescriptor()
        triangles.vertexBuffer = vertices; triangles.vertexFormat = .float3
        triangles.vertexStride = stride; triangles.triangleCount = count / 3; triangles.opaque = true
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        descriptor.geometryDescriptors = [triangles]
        let sizes = device.accelerationStructureSizes(descriptor: descriptor)
        guard let scene = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(1, sizes.buildScratchBufferSize), options: .storageModePrivate),
              let compute = command.makeComputeCommandEncoder() else { return nil }
        compute.setComputePipelineState(expand)
        compute.setBuffer(vertices, offset: 0, index: 3)
        var start = 0
        for (index, body) in activeBodies.enumerated() where body.mesh.indexCount > 0 {
            var rotation = bodyRotations[index].map { SIMD4<Float>($0.quaternion.vector) } ?? .zero
            var parameters = SIMD2(UInt32(index), UInt32(start))
            compute.setBuffer(body.mesh.vertices, offset: 0, index: 0)
            compute.setBuffer(body.mesh.indices, offset: 0, index: 1)
            compute.setBuffer(centers, offset: body.originOffset * MemoryLayout<SIMD4<Float>>.stride, index: 2)
            compute.setBytes(&rotation, length: MemoryLayout<SIMD4<Float>>.stride, index: 4)
            compute.setBytes(&parameters, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 5)
            compute.dispatchThreads(MTLSize(width: body.mesh.indexCount, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: expand.threadExecutionWidth, height: 1, depth: 1))
            start += body.mesh.indexCount
        }
        compute.endEncoding()
        guard let builder = command.makeAccelerationStructureCommandEncoder() else { return nil }
        builder.build(accelerationStructure: scene, descriptor: descriptor, scratchBuffer: scratch, scratchBufferOffset: 0)
        builder.endEncoding()
        traceBuildCount += 1
        return TraceGeometry(scene: scene, vertices: vertices, origin: origin)
    }

    private func prepareTraceFrame(on command: MTLCommandBuffer, camera: Camera, studio: StudioSettings) -> TraceFrame? {
        guard let pipelines = tracePipelines else { return nil }
        let neutral = Self.neutralBodyColor(light: bodyAppearance.light)
        let styles = activeBodies.enumerated().map { index, body in
            let finish = bodyAppearance.presets[index].flatMap(SurfaceFinish.init)
                ?? SurfaceFinish(studio.finish, base: body.color ?? neutral)
            return SurfaceStyle(tint: SIMD4(finish.color, -1), response: finish.response, optical: finish.optical)
        }
        guard let materials = traceMaterialRing.upload(styles, device: device),
              let geometry = traceGeometry ?? buildTraceGeometry(on: command, expand: pipelines.expand) else { return nil }
        return TraceFrame(geometry: geometry, surface: pipelines.surface, materials: materials,
                          cameraOffset: SIMD4(SIMD3<Float>(camera.center - geometry.origin), 0))
    }

    private func prepareDrawIndices(camera: Camera, projection: simd_float4x4, pixels: Int,
                                    left: Double = -1, right: Double = 1) {
        drawIndices.removeAll(keepingCapacity: true)
        guard activeBodies.count >= 8, pixels > 0 else {
            drawIndices.append(contentsOf: activeBodies.indices); return
        }
        let transform = ViewportClip.preciseTransform(projection).transpose
        // Clip in the pane's own projection. Allow four pixels for strokes,
        // antialiasing and bodies which straddle the divider.
        let planes = ViewportClip.frustum.prefix(4).map { plane -> SIMD4<Double> in
            var padded = plane
            if plane.x != 0 { padded.w = plane.x > 0 ? -left : right }
            padded.w += 8 / Double(pixels)
            let local = transform * padded
            return local / simd_length(SIMD3(local.x, local.y, local.z))
        }
        drawIndices.reserveCapacity(activeBodies.count)
        for index in activeBodies.indices {
            if let sphere = activeBodies[index].mesh.drawSphere {
                let offset = bodyOffsets.indices.contains(index) ? bodyOffsets[index] : .zero
                var center = SIMD3(sphere.x, sphere.y, sphere.z)
                if let turn = bodyRotations[index] {
                    // Only a rigid rotation preserves the bounding radius. Match
                    // the origin-cell transform before applying the translation.
                    let q = turn.quaternion
                    guard abs(simd_length_squared(q.vector) - 1) < 1e-12 else {
                        drawIndices.append(index)
                        continue
                    }
                    center = turn.pivot + q.act(center - turn.pivot)
                }
                center = center + offset - camera.center
                let tolerance = (64 + simd_reduce_max(simd_abs(center)) + sphere.w) * 16 * Double(Float.ulpOfOne)
                let point = SIMD4(center, 1)
                if planes.contains(where: { simd_dot($0, point) < -sphere.w - tolerance }) { continue }
            }
            drawIndices.append(index)
        }
    }

    private func studioCoveragePass(_ pass: MTLRenderPassDescriptor, resolveDepth: Bool) -> MTLRenderPassDescriptor? {
        guard device.supportsFamily(.apple1), let output = pass.colorAttachments[0].texture,
              output.sampleCount == 1, output.pixelFormat == .bgra8Unorm,
              pass.colorAttachments[0].loadAction == .clear, pass.depthAttachment.loadAction == .clear else { return nil }
        if studioTargets?.color.width != output.width || studioTargets?.color.height != output.height {
            studioTargets = nil
            guard let color = makeTexture(.bgra8Unorm, width: output.width, height: output.height, storage: .memoryless, samples: Self.coverageSamples),
                  let depth = makeTexture(.depth32Float, width: output.width, height: output.height, storage: .memoryless, samples: Self.coverageSamples) else {
                return nil
            }
            studioTargets = (color, depth)
        }
        guard let studioTargets else { return nil }
        let result = Self.presentationPass(color: studioTargets.color, depth: studioTargets.depth, resolvingTo: output)
        result.colorAttachments[0].clearColor = pass.colorAttachments[0].clearColor
        if resolveDepth {
            result.depthAttachment.resolveTexture = pass.depthAttachment.texture
            result.depthAttachment.depthResolveFilter = .max
            result.depthAttachment.storeAction = .multisampleResolve
        }
        return result
    }

    private func prepareProbe(_ probe: StudioSettings.EnvironmentProbe, on command: MTLCommandBuffer) -> MTLTexture? {
        if let studioProbe, studioProbe.probe == probe { return studioProbe.texture }
        let w = SavedCameraView.Studio.environmentWidth, h = SavedCameraView.Studio.environmentHeight
        guard probe.data.count == w * h * 8,
              let texture = makeTexture(.rgba16Float, width: w, height: h, storage: .shared, usage: .shaderRead, mipmapped: true),
              let blit = command.makeBlitCommandEncoder() else { return nil }
        probe.data.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 8)
        }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        studioProbe = (probe, texture)
        return texture
    }

    private func resolveFocus(_ settings: StudioSettings, image: MTLTexture, depth: MTLTexture, output: MTLTexture,
                              projection: simd_float4x4, eye: SIMD3<Float>, on command: MTLCommandBuffer) -> Bool {
        let rows = projection.transpose.columns
        func xyz(_ r: SIMD4<Float>) -> SIMD3<Float> { SIMD3(r.x, r.y, r.z) }
        let c = simd_dot(xyz(rows.3), eye), density = simd_length(xyz(rows.1)) * Float(image.height) * 0.5
        let focalLength = Float(settings.focalLengthMM)
        let distance = c < 0 ? -1 / c : Float(image.height) * focalLength / (24 * density)
        let focus = min(Float(settings.focusOffsetMM), distance * 0.98)
        let radius = density * focalLength / (2 * Float(settings.aperture) * (distance - focus))
        let coefficients = SIMD4(simd_dot(xyz(rows.2), eye), rows.2.w, c, 0)
        let lens = SIMD4(focus, radius, min(36, max(4, Float(image.height) / 60)), 0)
        return command.drawScreen(studioFocusPipeline, into: output) { encoder in
            encoder.setFragmentTexture(image, index: 0); encoder.setFragmentTexture(depth, index: 1)
            encoder.fragmentValue(coefficients, at: 0); encoder.fragmentValue(lens, at: 1)
        }
    }

    func encode(on command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, camera: Camera, aspect: Float,
                blueprintSplit: Double? = nil, section: ViewportSection? = nil, light: Bool = false,
                contourWidth: Int = 1, framing: CaptureFraming? = nil, allowsBlueprintMultisampling: Bool = true,
                studio: StudioSettings? = nil, allowsStudioAmbientOcclusion: Bool = true,
                navigating: Bool = false) -> Bool {
        let reduce = navigating && hasNavigationMeshes && (studio == nil || studio?.forModel == true) && blueprintSplit == nil && section == nil
            && selectedFaces.isEmpty && selection.isEmpty && comparisonMeshes.isEmpty && bodyOffsets.isEmpty && bodyRotations.isEmpty
        if reduce { swapNavigationBuffers() }
        defer { if reduce { swapNavigationBuffers() } }
        let camera = camera.studioLens(studio)
        let destination = pass.colorAttachments[0].texture
        let focusing = studio?.depthOfField == true && studio?.inspectingSurface == false && blueprintSplit == nil
        if focusing, let destination {
            guard pass.depthAttachment.texture?.usage.contains(.shaderRead) == true else { return false }
            if studioFocusTarget?.width != destination.width || studioFocusTarget?.height != destination.height {
                studioFocusTarget = makeTexture(.bgra8Unorm, width: destination.width, height: destination.height,
                                                storage: .private, usage: [.shaderRead, .renderTarget])
            }
            guard let studioFocusTarget else { return false }
            pass.colorAttachments[0].texture = studioFocusTarget
        } else { studioFocusTarget = nil }
        defer { if focusing { pass.colorAttachments[0].texture = destination } }
        var probe: MTLTexture?
        if let studio, studio.environment == .imported, let envProbe = studio.environmentProbe {
            guard let texture = prepareProbe(envProbe, on: command) else { return false }
            probe = texture
        }
        let colorTexture = pass.colorAttachments[0].texture
        let divider = colorTexture.flatMap { ViewportDivider(blueprintSplit, drawableWidth: $0.width)?.column }
        let hasSurfaces = activeBodies.contains { $0.mesh.indexCount > 0 }
        if divider == nil || !hasSurfaces { blueprintTargets = nil }
        let targets: BlueprintTargets? = if let colorTexture, divider != nil, hasSurfaces, blueprintPipelines != nil, allowsBlueprintMultisampling {
            reusableBlueprintTargets(width: colorTexture.width, height: colorTexture.height)
        } else { nil }
        let contourDepth: MTLTexture? = if targets == nil, divider != nil, section == nil, hasSurfaces,
                                           let depth = pass.depthAttachment.texture, depth.usage.contains(.shaderRead) { depth } else { nil }
        guard prepareFlexibleSurfaces(), let frame = prepareFrameOrigins(center: camera.center) else { return false }
        let sectionEquation = section.map { SIMD4<Float>($0.equation(relativeTo: camera.center)) }
        func projectionMatrix(_ projection: Camera.Projection? = nil) -> simd_float4x4 {
            let matrix = camera.matrix(aspect: framing?.sourceAspect ?? aspect, projection: projection, relativeTo: camera.center)
            return framing?.transform(matrix) ?? matrix
        }
        let shadedProjection = projectionMatrix(), inspecting = studio?.inspectingSurface == true
        let pixels = min(colorTexture?.width ?? 0, colorTexture?.height ?? 0)
        let splitX = divider.map { 2 * Double($0) / Double(max(1, colorTexture?.width ?? 0)) - 1 }
        prepareDrawIndices(camera: camera, projection: shadedProjection, pixels: pixels, right: splitX ?? 1)
        transparentStart = nil
        if studio != nil, !inspecting, bodyAppearance.presets.values.contains(where: \.translucent) {
            // Keep opaque order. Sort only the glass, calculating each depth once.
            let eye = SIMD3<Double>(camera.eyeDirection)
            transparentBodies.removeAll(keepingCapacity: true)
            drawIndices.removeAll { index in
                guard bodyAppearance.presets[index]?.translucent == true else { return false }
                let bounds = studioBounds(index)
                let depth = bounds.map { simd_dot($0.minimum + $0.maximum, eye) } ?? -.infinity
                transparentBodies.append((index, depth))
                return true
            }
            if !transparentBodies.isEmpty {
                transparentStart = drawIndices.count
                transparentBodies.sort { $0.depth < $1.depth }
                drawIndices.append(contentsOf: transparentBodies.lazy.map(\.index))
            }
        }
        var studioLighting = studio?.lighting ?? .init()
        let sceneBounds = if let studio, section == nil, !inspecting,
            studio.lightRig == .gallery || (divider == nil && (studio.showsGroundShadow || studio.showsAmbientOcclusion)) {
            lightingBounds()
        } else { nil as StudioGroundShadow.Bounds? }
        if studio?.lightRig == .gallery, !inspecting {
            studioLighting.gallery = galleryFrame(relativeTo: camera.center, bounds: sceneBounds ?? lightingBounds())
        }
        func setProjection(on encoder: MTLRenderCommandEncoder, projection: Camera.Projection? = nil, usesStudioLighting: Bool = false) {
            let transform = projection == nil ? shadedProjection : projectionMatrix(projection)
            encoder.vertexValue(transform, at: 1)
            let eyeDirection = camera.eyeDirection
            let perspectiveRow = SIMD3(transform.columns.0.w, transform.columns.1.w, transform.columns.2.w)
            encoder.fragmentValue(SIMD4(eyeDirection, -simd_dot(perspectiveRow, eyeDirection)), at: 2)
            var lighting = StudioSettings.Lighting()
            if usesStudioLighting, let studio {
                switch studio.inspection {
                case .draft:
                    lighting.draft = SIMD4(studio.draftDirection.vector, Float(sin(studio.draftAngle * .pi / 180)))
                case .zebra:
                    let right = simd_normalize(SIMD3(transform.columns.0.x, transform.columns.1.x, transform.columns.2.x))
                    let up = simd_normalize(SIMD3(transform.columns.0.y, transform.columns.1.y, transform.columns.2.y))
                    let angle = Float(studio.zebraAngle * .pi / 180)
                    lighting.zebra = SIMD4(up * cos(angle) - right * sin(angle), Float(studio.zebraCount))
                case .off: lighting = studioLighting
                }
            }
            if !allowsStudioAmbientOcclusion { lighting.occlusionRadius = 0 }
            encoder.fragmentValue(lighting, at: 3)
        }
        func setOrigins(on encoder: MTLRenderCommandEncoder) {
            if let buffer = frame.buffer { encoder.setVertexBuffer(buffer, offset: 0, index: 2) }
            else { originOffsetsScratch.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) } }
        }
        var trace: TraceFrame?
        if divider == nil, !inspecting, let studio, studio.rayTracing, hasSurfaces, !usesVertexColor {
            guard let frame = prepareTraceFrame(on: command, camera: camera, studio: studio) else { return false }
            trace = frame
        } else if studio?.forModel != true && (!inspecting || studio?.rayTracing != true) { traceGeometry = nil }
        let shadow = if divider == nil, !inspecting, studio?.showsGroundShadow == true {
            prepareStudioGroundShadow(section: section, sceneBounds: sceneBounds, camera: camera, projection: shadedProjection,
                                      lighting: studioLighting, on: command)
        } else { nil as StudioGroundShadow.Receiver? }
        let solidDepth = pass.depthAttachment.texture
        let occlusion: StudioAmbientOcclusion.Frame? = if divider == nil, !inspecting, allowsStudioAmbientOcclusion,
            studio?.showsAmbientOcclusion == true, trace == nil || studio?.tracesOcclusion != true,
            let colorTexture, colorTexture.pixelFormat == .bgra8Unorm, colorTexture.sampleCount == 1,
            let solidDepth, solidDepth.pixelFormat == .depth32Float, solidDepth.sampleCount == 1,
            solidDepth.storageMode != .memoryless, solidDepth.usage.contains(.shaderRead) {
            prepareStudioAmbientOcclusion(section: section, sceneBounds: sceneBounds, camera: camera, projection: shadedProjection,
                                          width: colorTexture.width, height: colorTexture.height,
                                          originStarts: frame.starts, on: command, bindOrigins: setOrigins)
        } else { nil }
        var surfaces = geometryPipelines, backdrop = studioBackdropPipeline, receiverPipeline: MTLRenderPipelineState?
        let encoder: MTLRenderCommandEncoder
        if studio != nil, !inspecting, divider == nil, hasSurfaces,
           studio?.forModel != true || allowsStudioAmbientOcclusion,
           let blueprintPipelines, let studioBackdropMSAA,
           trace == nil || tracePipelines?.multisampled != nil,
           shadow == nil || studioGroundShadow?.multisampledReceiver != nil,
           let coverage = studioCoveragePass(pass, resolveDepth: occlusion != nil || focusing),
           let antialiased = command.makeRenderCommandEncoder(descriptor: coverage) {
            encoder = antialiased; surfaces = blueprintPipelines.geometry; backdrop = studioBackdropMSAA
            if trace != nil, let multisampled = tracePipelines?.multisampled { trace?.surface = multisampled }
            if shadow != nil { receiverPipeline = studioGroundShadow?.multisampledReceiver }
        } else {
            studioTargets = nil
            let originalDepthStore = pass.depthAttachment.storeAction
            if contourDepth != nil || occlusion != nil || focusing { pass.depthAttachment.storeAction = .store }
            defer { pass.depthAttachment.storeAction = originalDepthStore }
            guard let standard = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
            encoder = standard
        }
        if divider == nil, let gradient = studio?.gradient, pass.colorAttachments[0].clearColor.alpha == 1, let colorTexture {
            drawBackdrop(gradient, width: colorTexture.width, height: colorTexture.height, pipeline: backdrop, in: encoder)
        }
        setOrigins(on: encoder)
        setProjection(on: encoder, usesStudioLighting: studio != nil)
        encoder.setFragmentTexture(probe, index: 1)
        if let texture = colorTexture, let divider, let splitX {
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: divider, height: texture.height))
            draw(with: encoder, originStarts: frame.starts, pipelines: geometryPipelines, studio: studio)
            // Blueprint is always orthographic, even with a perspective model.
            transparentStart = nil
            prepareDrawIndices(camera: camera, projection: projectionMatrix(.orthographic), pixels: pixels, left: splitX)
            let scissor = MTLScissorRect(x: divider, y: 0, width: texture.width - divider, height: texture.height)
            let paper: SIMD4<Float> = light ? SIMD4(0.88, 0.92, 0.97, 1) : SIMD4(0.08, 0.14, 0.20, 1)
            let ink: SIMD4<Float> = light ? SIMD4(0.13, 0.31, 0.53, 1) : SIMD4(0.48, 0.75, 0.90, 1)
            let pixels = SIMD2(Float(texture.width), Float(texture.height))
            let framed = pixels * (framing?.clipScale ?? SIMD2(repeating: 1))
            let wire = BlueprintWireStyle(camera: camera, drawableSize: CGSize(width: CGFloat(framed.x), height: CGFloat(framed.y)),
                                          aspect: framing?.sourceAspect ?? aspect, backingScale: CGFloat(contourWidth))
            let featureInk = simd_mix(paper, ink, SIMD4(repeating: 0.85))
            if let targets, let blueprintPipelines {
                encoder.endEncoding()
                let blueprintPass = blueprintGeometryPass(targets, clear: pass.colorAttachments[0].clearColor, followsWithContour: section == nil)
                guard let blueprintEncoder = command.makeRenderCommandEncoder(descriptor: blueprintPass) else { return false }
                blueprintEncoder.setScissorRect(scissor); setOrigins(on: blueprintEncoder)
                setProjection(on: blueprintEncoder, projection: .orthographic)
                draw(with: blueprintEncoder, originStarts: frame.starts, pipelines: blueprintPipelines.geometry,
                     faceColor: paper, edgeColor: featureInk, section: sectionEquation,
                     stroke: BlueprintStroke(pipeline: blueprintPipelines.stroke, pixels: pixels, style: wire, fringe: 0))
                blueprintEncoder.endEncoding()
                if section == nil, !encodeBlueprintContour(on: command, pipeline: blueprintPipelines.contour,
                    color: targets.color, depth: targets.depth, resolve: targets.resolved, scissor: scissor,
                    scale: wire.backingScale, ink: ink) { return false }
                return command.drawScreen(blueprintPipelines.composite, into: texture, load: .load, scissor: scissor) {
                    $0.setFragmentTexture(targets.resolved, index: 0)
                }
            }
            encoder.setScissorRect(scissor); setProjection(on: encoder, projection: .orthographic)
            draw(with: encoder, originStarts: frame.starts, pipelines: geometryPipelines, faceColor: paper,
                 edgeColor: featureInk, section: sectionEquation,
                 stroke: BlueprintStroke(pipeline: blueprintStrokePipeline, pixels: pixels, style: wire, fringe: 0.5))
            encoder.endEncoding()
            if let contourDepth {
                return encodeBlueprintContour(on: command, pipeline: blueprintContourPipeline, color: texture,
                    depth: contourDepth, scissor: scissor, scale: wire.backingScale, ink: ink)
            }
        } else {
            draw(with: encoder, originStarts: frame.starts, pipelines: surfaces, section: sectionEquation,
                 studio: studio, trace: trace, allowBatch: true)
            if let shadow {
                studioGroundShadow?.draw(shadow, camera: camera, projection: shadedProjection, pipeline: receiverPipeline, in: encoder)
            }
            encoder.endEncoding()
            if let occlusion, let colorTexture, let solidDepth, let studioAmbientOcclusion {
                guard studioAmbientOcclusion.composite(occlusion, into: colorTexture, solidDepth: solidDepth, on: command) else { return false }
            }
            if let trace { traceGeometry = trace.geometry }
            if focusing, let studio, let colorTexture, let solidDepth, let destination {
                return resolveFocus(studio, image: colorTexture, depth: solidDepth, output: destination,
                                    projection: shadedProjection, eye: camera.eyeDirection, on: command)
            }
        }
        return true
    }

    private func drawBackdrop(_ gradient: StudioSettings.Gradient, width: Int, height: Int,
                              pipeline: MTLRenderPipelineState, in encoder: MTLRenderCommandEncoder) {
        let radians = gradient.angle * .pi / 180, x = sin(radians), y = cos(radians)
        let dx = x * Double(width), dy = y * Double(height), extent = abs(dx) + abs(dy)
        encoder.setRenderPipelineState(pipeline); encoder.setDepthStencilState(diagnosticDepth)
        encoder.fragmentValue(SIMD4(gradient.start.rgb, Float(x / extent)), at: 0)
        encoder.fragmentValue(SIMD4(gradient.end.rgb, Float(y / extent)), at: 1)
        encoder.fragmentValue(Float(-(min(0, dx) + min(0, dy)) / extent), at: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func prepareFrameOrigins(center: SIMD3<Double>) -> (starts: [UInt32], buffer: MTLBuffer?)? {
        originOffsetsScratch.removeAll(keepingCapacity: true)
        var starts: [UInt32] = []; starts.reserveCapacity(origins.count)
        for batch in origins {
            starts.append(UInt32(originOffsetsScratch.count))
            for origin in batch { originOffsetsScratch.append(SIMD4(SIMD3<Float>(origin - center), 0)) }
        }
        let byteCount = originOffsetsScratch.count * MemoryLayout<SIMD4<Float>>.stride
        if byteCount <= 4_096 { return (starts, nil) }
        guard let buffer = originRing.next(device: device, length: byteCount, minimum: 8_192) else { return nil }
        _ = originOffsetsScratch.withUnsafeBytes { memcpy(buffer.contents(), $0.baseAddress!, $0.count) }
        return (starts, buffer)
    }

    private func reusableBlueprintTargets(width: Int, height: Int) -> BlueprintTargets? {
        if let blueprintTargets, blueprintTargets.color.width == width, blueprintTargets.color.height == height { return blueprintTargets }
        blueprintTargets = nil
        guard let resolved = makeTexture(.bgra8Unorm, width: width, height: height, storage: .private, usage: [.renderTarget, .shaderRead]),
              let color = makeTexture(.bgra8Unorm, width: width, height: height, storage: .private, usage: .renderTarget, samples: Self.coverageSamples),
              let depth = makeTexture(.depth32Float, width: width, height: height, storage: .private, usage: [.renderTarget, .shaderRead], samples: Self.coverageSamples) else {
            return nil
        }
        let targets = BlueprintTargets(color: color, depth: depth, resolved: resolved)
        blueprintTargets = targets
        return targets
    }

    private func blueprintGeometryPass(_ targets: BlueprintTargets, clear: MTLClearColor, followsWithContour: Bool) -> MTLRenderPassDescriptor {
        let pass = Self.presentationPass(color: targets.color, depth: targets.depth, resolvingTo: followsWithContour ? nil : targets.resolved)
        pass.colorAttachments[0].clearColor = clear
        if followsWithContour {
            pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.storeAction = .store
        }
        return pass
    }

    private func encodeBlueprintContour(on command: MTLCommandBuffer, pipeline: MTLRenderPipelineState,
                                        color: MTLTexture, depth: MTLTexture, resolve: MTLTexture? = nil,
                                        scissor: MTLScissorRect, scale: Float, ink: SIMD4<Float>) -> Bool {
        command.drawScreen(pipeline, into: color, load: .load, resolve: resolve, scissor: scissor) { encoder in
            encoder.setFragmentTexture(depth, index: 0)
            encoder.fragmentValue(ink, at: 0)
            encoder.fragmentValue(SIMD4(Float(scissor.x), scale, 1.55, 0), at: 1)
        }
    }

    private static func setVertexRotation(_ value: SIMD4<Float>, on encoder: MTLRenderCommandEncoder) {
        encoder.vertexValue(value, at: 6)
    }

    private func draw(with encoder: MTLRenderCommandEncoder, originStarts: [UInt32], pipelines: GeometryPipelines,
                      faceColor: SIMD4<Float> = .zero, edgeColor: SIMD4<Float> = .zero,
                      section: SIMD4<Float>? = nil, stroke: BlueprintStroke? = nil, studio rig: StudioSettings? = nil,
                      trace: TraceFrame? = nil, allowBatch: Bool = false) {
        // Model lighting uses the same surface pipeline as a photograph. Keep all modeling
        // overlays and hit feedback, including reference ghosts, face picks and dragged dimensions.
        let studio = rig?.forModel == true ? nil : rig
        let style = bodyAppearance, neutral = Self.neutralBodyColor(light: style.light)
        let targetTint = style.interactionColors?.accent ?? (style.light ? SIMD3(0.15, 0.39, 0.92) : SIMD3(0.22, 0.74, 0.97))
        let toolTint = style.interactionColors?.alternate ?? (style.light ? SIMD3(0.67, 0.32, 0.02) : SIMD3(0.96, 0.62, 0.10))
        let reviewColor: SIMD4<Float> = faceColor.w == 0 ? SIMD4(0.89, 0.67, 0.36, -1)
            : (style.light ? SIMD4(0.98, 0.86, 0.65, 1) : SIMD4(0.37, 0.26, 0.14, 1))
        let bodiesOriginBase = originStarts[OriginBatch.bodies.rawValue]
        let vertexRotations = bodyRotations.mapValues { SIMD4<Float>($0.quaternion.vector) }
        var currentRotation = SIMD4<Float>.zero
        Self.setVertexRotation(currentRotation, on: encoder)
        func setRotation(for index: Int? = nil) {
            let rotation = index.flatMap { vertexRotations[$0] } ?? .zero
            guard rotation != currentRotation else { return }
            Self.setVertexRotation(rotation, on: encoder); currentRotation = rotation
        }
        func surfaceStyle(_ tint: SIMD4<Float>, finish: SurfaceFinish?, mesh: CachedMesh?, decal: StudioDecalPlacement? = nil) -> SurfaceStyle {
            let turnedAxis = mesh?.turnedAxis ?? 2
            var response = finish?.response ?? .zero
            if response.w == 4 && turnedAxis != 2 { response.w = turnedAxis == 0 ? 6 : 7 }
            if (response.w == 31 || response.w == 32 || response.w == 36 || response.w == 37), let bounds = mesh?.shadowBounds {
                let size = bounds.maximum - bounds.minimum
                response.z = size.z > max(size.x, size.y) ? -2 : (size.y > size.x ? -1 : 0)
            }
            if response.w == 9, let bounds = mesh?.shadowBounds {
                let size = bounds.maximum - bounds.minimum
                let diameter = max(size[(turnedAxis + 1) % 3], size[(turnedAxis + 2) % 3])
                response.z = max(4, Float((.pi * diameter / 1.85).rounded()))
                if turnedAxis != 2 { response.w = turnedAxis == 0 ? 10 : 11 }
            }
            return SurfaceStyle(tint: tint, response: response, decalU: decal?.u ?? .zero, decalV: decal?.v ?? .zero, optical: finish?.optical ?? SIMD2(1, 1))
        }
        func color(_ tint: SIMD4<Float>, finish: SurfaceFinish? = nil, mesh: CachedMesh? = nil, decal: StudioDecalPlacement? = nil) {
            encoder.fragmentValue(surfaceStyle(tint, finish: finish, mesh: mesh, decal: decal), at: 0)
        }
        func sectionPlane(_ e: SIMD4<Float>) { encoder.fragmentValue(e, at: 1) }
        func setOriginStart(_ s: UInt32) { encoder.vertexValue(s, at: 3) }
        func lineDepthOffset(_ a: Float) { encoder.vertexValue(a, at: 4) }
        func drawOverlay(_ overlay: Overlay, batch: OriginBatch, depth: MTLDepthStencilState, bias: Float = 0) {
            setRotation(); setOriginStart(originStarts[batch.rawValue])
            encoder.setDepthStencilState(depth); encoder.setDepthBias(bias, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(overlay.buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: overlay.primitive, vertexStart: 0, vertexCount: overlay.count)
        }
        func drawBodyLines(_ keyPath: KeyPath<CachedMesh, Overlay?>, bias: Float = 0, depthOffset: Float = 0,
                           halfWidth: Float = BlueprintWireStyle.featureHalfWidth, tint: (Int) -> SIMD4<Float>?) {
            encoder.setDepthStencilState(edgeDepth)
            let offset: Float
            if let stroke {
                encoder.setRenderPipelineState(stroke.pipeline); encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
                encoder.vertexValue(SIMD4(stroke.pixels.x, stroke.pixels.y, halfWidth * stroke.style.backingScale, stroke.fringe), at: 5)
                offset = stroke.style.depthLift(halfWidth: halfWidth)
            } else {
                encoder.setDepthBias(bias, slopeScale: 0, clamp: 0); offset = depthOffset
            }
            if offset != 0 { lineDepthOffset(offset) }
            var lastColor: SIMD4<Float>?
            for index in drawIndices {
                let body = activeBodies[index]
                guard let overlay = body.mesh[keyPath: keyPath], let c = tint(index) else { continue }
                setRotation(for: index); setOriginStart(bodiesOriginBase + UInt32(body.originOffset))
                if c != lastColor { color(c); lastColor = c }
                encoder.setVertexBuffer(overlay.buffer, offset: 0, index: 0)
                if stroke != nil {
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: overlay.count / 2)
                } else { encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: overlay.count) }
            }
            if offset != 0 { lineDepthOffset(0) }
            if stroke != nil { encoder.setRenderPipelineState(pipelines.surface) }
        }
        encoder.setRenderPipelineState(pipelines.surface)
        sectionPlane(section ?? .zero); lineDepthOffset(0)
        var comparisonOffset = originStarts[OriginBatch.directComparison.rawValue]
        func drawGhosts(_ models: ArraySlice<CachedMesh>, tint: SIMD3<Float>, fill: Float, line: Float) {
            encoder.setRenderPipelineState(pipelines.datum); encoder.setDepthStencilState(diagnosticDepth)
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0); setRotation()
            for ghost in models {
                setOriginStart(comparisonOffset)
                encoder.setVertexBuffer(ghost.vertices, offset: 0, index: 0); color(SIMD4(tint, fill))
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: ghost.indexCount, indexType: .uint32,
                                              indexBuffer: ghost.indices, indexBufferOffset: 0)
                if let edges = ghost.edges {
                    encoder.setVertexBuffer(edges.buffer, offset: 0, index: 0); color(SIMD4(tint, line))
                    encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: edges.count)
                }
                comparisonOffset += UInt32(ghost.origins.count)
            }
            encoder.setRenderPipelineState(pipelines.surface); color(.zero)
        }
        // Render neighbors first without writing depth. The active source then
        // stays fully opaque, even when it sits inside a housing.
        if contextCount > 0, section == nil, studio == nil {
            let blue = style.light ? SIMD3<Float>(0.10, 0.32, 0.48) : SIMD3<Float>(0.31, 0.71, 0.95)
            drawGhosts(comparisonMeshes.prefix(contextCount), tint: blue, fill: 0.022, line: 0.19)
        }
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0); encoder.setDepthStencilState(faceDepth)
        if !activeBodies.isEmpty {
            let skipFinish = usesVertexColor || faceColor.w > 0 || studio?.inspectingSurface == true
            if let trace {
                // Reject hidden fragments before launching reflection and shadow rays.
                // No glass enters this pass, so overlapping lenses retain their original blend.
                let opaque = transparentStart ?? drawIndices.count
                if opaque >= 8, let depth = try? programs.render("viewportVertex", "studioDepthFragment",
                    samples: trace.surface === tracePipelines?.multisampled ? Self.coverageSamples : 1, depth: true) {
                    encoder.setRenderPipelineState(depth)
                    for index in drawIndices.prefix(opaque) {
                        let body = activeBodies[index], mesh = body.mesh
                        setRotation(for: index); setOriginStart(bodiesOriginBase + UInt32(body.originOffset))
                        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount,
                            indexType: .uint32, indexBuffer: mesh.indices, indexBufferOffset: 0)
                    }
                }
                encoder.setRenderPipelineState(trace.surface)
                encoder.setFragmentAccelerationStructure(trace.geometry.scene, bufferIndex: 4)
                encoder.setFragmentBuffer(trace.geometry.vertices, offset: 0, index: 5)
                encoder.setFragmentBuffer(trace.materials, offset: 0, index: 6)
                encoder.fragmentValue(trace.cameraOffset, at: 7)
            }
            // Batch both full and frustum-culled assemblies via reusable triple-buffered pose/style rings.
            var packed: (mesh: AssemblyDraws, poses: MTLBuffer, styles: MTLBuffer, pipeline: MTLRenderPipelineState)?
            var reuse = false
            // The renderer uses independent draw slots. The OCCT interference
            // limit applies to authored solids, not repeated display instances.
            if allowBatch, style.coatings.isEmpty, allowsAssemblyBatch, (8...65_536).contains(activeBodies.count),
               !drawIndices.isEmpty, selectedFaces.isEmpty, trace == nil, studio?.decal == nil,
               let pipeline = pipelines.batch, transparentStart == nil || pipelines.translucentBatch != nil {
                if !triedBatch {
                    if allowsInstancing { assemblyBatch = .instances(activeBodies) }
                    if assemblyBatch == nil, (64...GeometryService.maximumAssemblyBodyCount).contains(activeBodies.count), let packPipeline,
                       let mesh = AssemblyBatch.prepare(activeBodies, device: device, queue: queue, pipeline: packPipeline) {
                        assemblyBatch = .packed(mesh)
                    }
                    // Oversized mixed assemblies can still share a pose/material
                    // table while drawing directly from the original buffers.
                    if assemblyBatch == nil, allowsInstancing, allowsStationaryReuse, activeBodies.count >= 64 {
                        assemblyBatch = .instances(activeBodies, includeShortRuns: true)
                    }
                    triedBatch = true
                }
                if let mesh = assemblyBatch, mesh.ready {
                    let count = mesh.isInstanced ? drawIndices.count : activeBodies.count
                    let poseBytes = count * MemoryLayout<AssemblyTransform>.stride
                    let styleBytes = count * MemoryLayout<SurfaceStyle>.stride
                    // Packed tables use body IDs. Instanced tables use draw slots, so
                    // retain the depth-sorted glass suffix to catch a change of order.
                    let end = drawIndices.endIndex
                    let glass = drawIndices[(mesh.isInstanced ? transparentStart ?? end : end)...]
                    let stable = allowsStationaryReuse && studio == nil && comparisonMeshes.isEmpty
                        && drawIndices.count == activeBodies.count
                    if stable, let saved = stationary.saved, saved.base == bodiesOriginBase,
                       saved.finish == rig?.finish, saved.glass.elementsEqual(glass) {
                        if saved.rotations == bodyRotations {
                            packed = (mesh, saved.poses, saved.styles, pipeline)
                        } else if let updated = poseRing.next(device: device, length: poseBytes) {
                            // Keep in-flight buffers immutable and share the material table.
                            // Reset parts that have stopped as well as those moving now.
                            memcpy(updated.contents(), saved.poses.contents(), poseBytes)
                            let entries = updated.contents().bindMemory(to: AssemblyTransform.self, capacity: count)
                            func refresh(_ index: Int, _ slot: Int) {
                                entries[slot] = AssemblyTransform(rotation: vertexRotations[index] ?? .zero,
                                                                 origin: entries[slot].origin)
                            }
                            if glass.isEmpty {
                                for i in saved.rotations.keys where i < count && i >= 0 { refresh(i, i) }
                                for i in bodyRotations.keys where i < count && i >= 0 { refresh(i, i) }
                            } else {
                                for (slot, i) in drawIndices.enumerated() where saved.rotations[i] != bodyRotations[i] {
                                    refresh(i, slot)
                                }
                            }
                            packed = (mesh, updated, saved.styles, pipeline)
                        }
                        reuse = packed != nil
                        if reuse { reusedFrameCount += 1 }
                    } else if stable, stationary.started,
                              let poses = device.makeBuffer(length: poseBytes, options: .storageModeShared),
                              let styles = device.makeBuffer(length: styleBytes, options: .storageModeShared) {
                        stationary.saved = (poses, styles, bodiesOriginBase, rig?.finish, Array(glass), bodyRotations)
                        packed = (mesh, poses, styles, pipeline)
                    } else if let poses = poseRing.next(device: device, length: poseBytes),
                              let styles = styleRing.next(device: device, length: styleBytes) {
                        if stable { stationary.started = true }
                        packed = (mesh, poses, styles, pipeline)
                    }
                }
            }
            let batchCount = packed?.mesh.isInstanced == true ? drawIndices.count : activeBodies.count
            let poses = packed?.poses.contents().bindMemory(to: AssemblyTransform.self, capacity: batchCount)
            let styles = packed?.styles.contents().bindMemory(to: SurfaceStyle.self, capacity: batchCount)
            let compactSlots = packed?.mesh.isInstanced == true
            var blending = false
            for (slot, index) in drawIndices.prefix(reuse ? 0 : drawIndices.count).enumerated() {
                let body = activeBodies[index]
                if packed == nil, !skipFinish, slot == transparentStart {
                    blending = true
                    if let trace, let optics = try? programs.render("viewportVertex", "studioTraceFragment",
                        samples: trace.surface === tracePipelines?.multisampled ? Self.coverageSamples : 1, depth: true, blend: .alpha) {
                        encoder.setRenderPipelineState(optics)
                    } else { encoder.setRenderPipelineState(pipelines.datum) }
                }
                let mesh = body.mesh, isChanged = studio == nil && style.changedBodies.contains(index)
                let checkingInterference = studio == nil && style.checkingInterference
                let finish: SurfaceFinish? = (skipFinish || isChanged || checkingInterference) ? nil
                    : (style.presets[index].flatMap(SurfaceFinish.init) ?? rig.map { SurfaceFinish($0.finish, base: body.color ?? neutral) })
                let base = finish?.color ?? body.color ?? neutral
                let tint: SIMD4<Float> = if style.previewHighlights.contains(index) {
                        SIMD4(simd_mix(base, SIMD3(0.04, 0.98, 0.82), SIMD3(repeating: 0.88)), -1)
                    }
                    else if usesVertexColor { faceColor }
                    else if isChanged && !comparisonMeshes.isEmpty { SIMD4(0.24, 0.74, 0.89, -1) }
                    else if isChanged { reviewColor }
                    else if faceColor.w > 0 { faceColor }
                    else if checkingInterference { SIMD4(neutral, -1) }
                    else if studio == nil, style.showingRoles, style.tools.contains(index) { SIMD4(simd_mix(base, toolTint, SIMD3(repeating: 0.35)), -1) }
                    else if studio == nil, style.showingRoles, style.selectedBodies.contains(index) { SIMD4(simd_mix(base, targetTint, SIMD3(repeating: 0.35)), -1) }
                    else { SIMD4(base, -1) }
                if let poses, let styles {
                    let target = compactSlots ? slot : index
                    poses[target] = AssemblyTransform(rotation: vertexRotations[index] ?? .zero,
                                                      origin: SIMD4(bodiesOriginBase + UInt32(body.originOffset), 0, 0, 0))
                    styles[target] = surfaceStyle(tint, finish: finish, mesh: mesh)
                    continue
                }
                setRotation(for: index); setOriginStart(bodiesOriginBase + UInt32(body.originOffset))
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                var mark: StudioDecalPlacement?
                if let decal = studio?.decal, style.sources.indices.contains(index), style.sources[index].0 == decal.body,
                   let (placement, texture) = decalSurface(decal, mesh: style.sources[index].1) {
                    mark = placement; encoder.setFragmentTexture(texture, index: 2)
                }
                func triangles(_ range: Range<Int>, color surfaceTint: SIMD4<Float>, finish: SurfaceFinish? = nil,
                               decal: StudioDecalPlacement? = nil) {
                    guard !range.isEmpty else { return }
                    color(surfaceTint, finish: finish, mesh: mesh, decal: decal)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                                  indexBuffer: mesh.indices, indexBufferOffset: range.lowerBound * MemoryLayout<UInt32>.stride)
                }
                var start = 0
                let ranges = studio == nil ? (selectedFaces[index] ?? []) : (mark.flatMap { mesh.faces[$0.face] } ?? [])
                if !style.coatings.isEmpty, !skipFinish, !isChanged, !checkingInterference,
                   !style.previewHighlights.contains(index), style.sources.indices.contains(index),
                   let id = style.sources[index].0, let coatings = style.coatings[id] {
                    let source = style.sources[index].1
                    // Selection takes priority over coatings. Preserve decal coordinates on the marked face.
                    var spans: [(Range<Int>, SurfaceFinish?, Bool)] = []
                    var seen = Set<UInt32>()
                    for key in coatings.keys.sorted() {
                        guard let ordinal = source.faceOrdinal(for: source.preferredFaceReference(key)),
                              seen.insert(ordinal).inserted, let painted = mesh.faces[ordinal],
                              let preset = coatings[key], let material = SurfaceFinish(preset) else { continue }
                        for span in painted where mark != nil || !ranges.contains(span) {
                            spans.append((span, material, ordinal == mark?.face))
                        }
                    }
                    for span in ranges where !spans.contains(where: { $0.0 == span }) {
                        spans.append((span, nil, mark != nil))
                    }
                    for (span, material, marked) in spans.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
                        guard start <= span.lowerBound else { continue }
                        triangles(start..<span.lowerBound, color: tint, finish: finish)
                        let color = material.map { SIMD4($0.color, -1) } ?? (marked ? tint : SIMD4(selectionTint, -1))
                        triangles(span, color: color, finish: material ?? (marked ? finish : nil), decal: marked ? mark : nil)
                        start = span.upperBound
                    }
                    triangles(start..<mesh.indexCount, color: tint, finish: finish)
                    continue
                }
                for selected in ranges {
                    triangles(start..<selected.lowerBound, color: tint, finish: finish)
                    if let mark { triangles(selected, color: tint, finish: finish, decal: mark) }
                    else { triangles(selected, color: SIMD4(selectionTint, -1)) }
                    start = selected.upperBound
                }
                triangles(start..<mesh.indexCount, color: tint, finish: finish)
            }
            if let packed {
                encoder.setRenderPipelineState(packed.pipeline)
                encoder.setVertexBuffer(packed.poses, offset: 0, index: 7)
                encoder.setFragmentBuffer(packed.styles, offset: 0, index: 0)
                packed.mesh.encode(encoder, bodies: activeBodies, drawIndices: drawIndices, wires: false,
                                   transparentStart: transparentStart, blending: pipelines.translucentBatch)
                if packed.mesh.isInstanced { instancedDrawCount += 1 }
                batchDrawCount += 1
            }
            if blending || trace != nil || packed != nil { encoder.setRenderPipelineState(pipelines.surface) }
            if !flexibleDraws.isEmpty {
                setRotation(); setOriginStart(originStarts[OriginBatch.flexible.rawValue])
                for draw in flexibleDraws {
                    let finish = SurfaceFinish(draw.preset), panel = draw.preset == .wovenLinen
                    if panel, faceColor.w == 0 { encoder.setRenderPipelineState(pipelines.datum) }
                    color(faceColor.w > 0 ? faceColor : SIMD4(finish?.color ?? neutral, panel ? -2 : -1), finish: finish)
                    encoder.setVertexBuffer(draw.vertices, offset: 0, index: 0)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: draw.count, indexType: .uint32,
                                                  indexBuffer: draw.indices, indexBufferOffset: 0)
                }
                encoder.setRenderPipelineState(pipelines.surface)
            }
            gpuMembraneCount = 0
            if !membranePatches.isEmpty, let mesh = membranePipelines {
                let finish = SurfaceFinish(.wovenLinen)
                color(faceColor.w > 0 ? faceColor : SIMD4(finish?.color ?? neutral, -2), finish: finish)
                encoder.setRenderPipelineState(pipelines.surface === geometryPipelines.surface ? mesh.single : mesh.multisample)
                let stride = MemoryLayout<MembranePatch>.stride
                membranePatches.withUnsafeBufferPointer { patches in
                    guard let base = patches.baseAddress else { return }
                    var start = 0
                    while start < patches.count {
                        let count = min(4095 / stride, patches.count - start)
                        setOriginStart(originStarts[OriginBatch.membranes.rawValue] + UInt32(start))
                        encoder.setVertexBytes(base.advanced(by: start), length: count * stride, index: 0)
                        encoder.drawIndexedPrimitives(type: .triangle, indexCount: MembranePatch.indices.count,
                            indexType: .uint16, indexBuffer: mesh.indices, indexBufferOffset: 0, instanceCount: count)
                        start += count
                    }
                }
                gpuMembraneCount = membranePatches.count
                encoder.setRenderPipelineState(pipelines.surface)
            }
            if rig?.showsModelEdges ?? true {
                if style.showsTangentEdges {
                    let tangentColor: SIMD4<Float> = edgeColor.w > 0
                        ? (style.light ? SIMD4(0.38, 0.52, 0.66, 1) : SIMD4(0.29, 0.46, 0.57, 1))
                        : (style.light ? SIMD4(0.44, 0.52, 0.58, 1) : SIMD4(0.24, 0.33, 0.39, 1))
                    drawBodyLines(\.tangentEdges, depthOffset: 0.0005, halfWidth: BlueprintWireStyle.tangentHalfWidth) { _ in tangentColor }
                }
                let outline = edgeColor.w > 0 ? edgeColor
                    : (style.increasedContrast ? SIMD4(0.015, 0.015, 0.015, 1) : SIMD4(0.07, 0.17, 0.22, 1))
                if let packed, let pipeline = pipelines.wires {
                    encoder.setDepthStencilState(edgeDepth); encoder.setDepthBias(-0.00008, slopeScale: 0, clamp: 0)
                    encoder.setRenderPipelineState(pipeline); color(outline)
                    packed.mesh.encode(encoder, bodies: activeBodies, drawIndices: drawIndices, wires: true,
                                       transparentStart: transparentStart)
                    encoder.setRenderPipelineState(pipelines.surface)
                } else { drawBodyLines(\.edges, bias: -0.00008) { _ in outline } }
            }
        } else if studio == nil {
            setOriginStart(originStarts[OriginBatch.world.rawValue]); color(.zero)
            encoder.setVertexBuffer(axes, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: Self.datumAxes.count)
        }
        if section != nil, let sectionFill {
            setRotation(); setOriginStart(originStarts[OriginBatch.section.rawValue]); sectionPlane(.zero)
            let focus = studio == nil ? focusedSectionBody.flatMap { sectionRanges[$0] } : nil
            func drawCap(_ overlay: Overlay, range: Range<Int>?, base: SIMD4<Float>, highlight: SIMD4<Float>,
                         depth: MTLDepthStencilState, bias: Float) {
                encoder.setDepthStencilState(depth); encoder.setDepthBias(bias, slopeScale: 0, clamp: 0)
                encoder.setVertexBuffer(overlay.buffer, offset: 0, index: 0)
                func emit(_ r: Range<Int>) {
                    guard !r.isEmpty else { return }
                    encoder.drawPrimitives(type: overlay.primitive, vertexStart: r.lowerBound, vertexCount: r.count)
                }
                color(base)
                if let range, !range.isEmpty { emit(0..<range.lowerBound); emit(range.upperBound..<overlay.count); color(highlight); emit(range) }
                else { emit(0..<overlay.count) }
            }
            drawCap(sectionFill, range: focus?.fill, base: SIMD4(0.91, 0.72, 0.45, 2),
                    highlight: SIMD4(0.44, 0.83, 0.94, 2), depth: faceDepth, bias: -0.00001)
            if let sectionOutline {
                drawCap(sectionOutline, range: focus?.outline, base: SIMD4(0.38, 0.23, 0.11, 1),
                        highlight: SIMD4(0.04, 0.32, 0.55, 1), depth: edgeDepth, bias: -0.00008)
            }
            sectionPlane(section ?? .zero)
        }
        if studio != nil { return }
        if comparisonMeshes.count > contextCount, section == nil {
            let amber = style.light ? SIMD3<Float>(0.74, 0.30, 0.03) : SIMD3<Float>(1, 0.68, 0.24)
            drawGhosts(comparisonMeshes.dropFirst(contextCount), tint: amber, fill: 0.085, line: 0.66)
        }
        if !datums.isEmpty || !interiorPlane.isEmpty {
            encoder.setRenderPipelineState(pipelines.datum); sectionPlane(.zero); color(.zero)
            for overlay in datums { drawOverlay(overlay, batch: .planes, depth: edgeDepth) }
            for overlay in interiorPlane { drawOverlay(overlay, batch: .planes, depth: diagnosticDepth) }
            encoder.setRenderPipelineState(pipelines.surface); sectionPlane(section ?? .zero)
        }
        if let sketchLines { color(.zero); drawOverlay(sketchLines, batch: .sketches, depth: edgeDepth, bias: -0.00008) }
        if !style.selectedBodies.isEmpty || !style.tools.isEmpty {
            drawBodyLines(\.edges, bias: -0.00008, halfWidth: 0.65) { index in
                guard let tint = style.tools.contains(index) ? toolTint : (style.selectedBodies.contains(index) ? targetTint : nil) else { return nil }
                return style.increasedContrast ? (style.light ? SIMD4(0, 0, 0, 1) : SIMD4(repeating: 1)) : SIMD4(tint, 1)
            }
        }
        color(.zero)
        if let holePlacement {
            // Lift coplanar lines in clip space so the ring stays continuous on sloped faces.
            lineDepthOffset(0.0005)
            drawOverlay(holePlacement, batch: .holeGuide, depth: edgeDepth)
            lineDepthOffset(0)
        }
        let postOverlays: [([Overlay], OriginBatch, MTLDepthStencilState, Float)] = [
            (selection, .selection, edgeDepth, -0.00012),
            (interference.map { [$0] } ?? [], .interference, diagnosticDepth, 0),
            (profileDiagnostic.map { [$0] } ?? [], .sketches, diagnosticDepth, 0)
        ]
        for (overlays, batch, depth, bias) in postOverlays {
            for overlay in overlays { drawOverlay(overlay, batch: batch, depth: depth, bias: bias) }
        }
        if let referenceRepair { sectionPlane(.zero); drawOverlay(referenceRepair, batch: .referenceRepair, depth: diagnosticDepth) }
    }

    private nonisolated static func buffer<T>(_ device: MTLDevice, values: [T]) -> MTLBuffer? {
        values.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress, !bytes.isEmpty else { return nil }
            return device.makeBuffer(bytes: start, length: bytes.count, options: .storageModeShared)
        }
    }

    private static func neutralBodyColor(light: Bool) -> SIMD3<Float> {
        light ? SIMD3(0.55, 0.66, 0.74) : SIMD3(0.60, 0.69, 0.76)
    }

    private static let datumAxes: [Vertex] = [
        Vertex(.zero, color: SIMD3(0.90, 0.33, 0.34)), Vertex(SIMD3(18, 0, 0), color: SIMD3(0.90, 0.33, 0.34)),
        Vertex(.zero, color: SIMD3(0.31, 0.75, 0.47)), Vertex(SIMD3(0, 18, 0), color: SIMD3(0.31, 0.75, 0.47)),
        Vertex(.zero, color: SIMD3(0.34, 0.62, 0.98)), Vertex(SIMD3(0, 0, 18), color: SIMD3(0.34, 0.62, 0.98))
    ]
}
