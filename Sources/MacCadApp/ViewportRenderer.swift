import Foundation
import MacCadCore
import MacCadSketch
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
        let positionAndOrigin: SIMD4<UInt32>
        let normal: SIMD4<Float>
        let color: SIMD4<Float>

        init(_ position: SIMD3<Float>, normal: SIMD3<Float> = .zero, color: SIMD3<Float>, opacity: Float = 1,
             originIndex: Int = 0) {
            positionAndOrigin = SIMD4(position.x.bitPattern, position.y.bitPattern, position.z.bitPattern, UInt32(originIndex))
            self.normal = SIMD4(normal, 0)
            self.color = SIMD4(color, opacity)
        }
    }

    private enum OriginBatch: Int, CaseIterable {
        case world, bodies, sketches, selection, section, holeGuide, interference, planes
    }

    private struct GridOrigins {
        private static let cellWidth = 64.0
        private(set) var origins: [SIMD3<Double>] = []
        private var indices: [SIMD3<Double>: Int] = [:]
        private var lastOrigin: SIMD3<Double>?
        private var lastIndex = 0

        mutating func vertex(_ position: SIMD3<Double>, relativeTo origin: SIMD3<Double>,
                             normal: SIMD3<Float> = .zero, color: SIMD3<Float>) -> Vertex {
            // A body can span the whole modeling envelope. Center each vertex
            // in a nearby cell before narrowing its position to Float32.
            let cell: SIMD3<Double> = if simd_reduce_max(simd_abs(position)) <= Self.cellWidth / 2 {
                .zero
            } else {
                (position / Self.cellWidth).rounded(.toNearestOrEven) * Self.cellWidth
            }
            let cellOrigin = origin + cell
            if lastOrigin != cellOrigin {
                if let index = indices[cellOrigin] {
                    lastIndex = index
                } else {
                    lastIndex = origins.count
                    indices[cellOrigin] = lastIndex
                    origins.append(cellOrigin)
                }
                lastOrigin = cellOrigin
            }
            return Vertex(SIMD3<Float>(position - cell), normal: normal, color: color, originIndex: lastIndex)
        }
    }

    private struct Overlay {
        let buffer: MTLBuffer
        let count: Int
        let primitive: MTLPrimitiveType
    }

    struct BodyAppearance {
        var selectedBodies = IndexSet()
        var tool: Int? = nil
        var showingRoles = false
        var checkingInterference = false
        var changedBodies = IndexSet()
        var increasedContrast = false
        var light = false
        var showsTangentEdges = false
    }

    private struct BodyRanges {
        let surface: Range<Int>
        let edges: Range<Int>
        let faces: [UInt32: [Range<Int>]]
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    static let background = MTLClearColorMake(0.071, 0.082, 0.106, 1)
    private let pipeline: MTLRenderPipelineState
    private let datumPipeline: MTLRenderPipelineState
    private let blueprintContourPipeline: MTLRenderPipelineState
    private let faceDepth: MTLDepthStencilState
    private let edgeDepth: MTLDepthStencilState
    private let diagnosticDepth: MTLDepthStencilState
    private let axes: MTLBuffer
    private var vertices: MTLBuffer?
    private var indices: MTLBuffer?
    private var edges: MTLBuffer?
    private var tangentEdges: Overlay?
    private var sketchLines: MTLBuffer?
    private var indexCount = 0
    private var edgeVertexCount = 0
    private var sketchVertexCount = 0
    private var ranges: [BodyRanges] = []
    private var origins: [[SIMD3<Double>]] = OriginBatch.allCases.map { $0 == .world ? [.zero] : [] }
    var bodyAppearance = BodyAppearance()
    private var selectedFaces: [Range<Int>] = []
    private var selectionTint = SIMD3<Float>.zero
    private var selection: [Overlay] = []
    private var holePlacement: Overlay?
    private var interference: Overlay?
    private var profileDiagnostic: Overlay?
    private var sectionFill: Overlay?
    private var sectionOutline: Overlay?
    private var sectionRanges: [BodyVersion: (fill: Range<Int>, outline: Range<Int>)] = [:]
    var focusedSectionBody: BodyVersion?
    private var datums: [Overlay] = []
    private var interiorPlane: [Overlay] = []

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw Failure.unavailable
        }
        self.device = device
        self.queue = queue
        guard let library = try? device.makeDefaultLibrary(bundle: .main),
              let vertex = library.makeFunction(name: "viewportVertex"),
              let fragment = library.makeFunction(name: "viewportFragment"),
              let contourVertex = library.makeFunction(name: "blueprintContourVertex"),
              let contourFragment = library.makeFunction(name: "blueprintContourFragment") else {
            throw Failure.shaders
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let color = descriptor.colorAttachments[0]!
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        datumPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let contourDescriptor = MTLRenderPipelineDescriptor()
        contourDescriptor.vertexFunction = contourVertex
        contourDescriptor.fragmentFunction = contourFragment
        contourDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        blueprintContourPipeline = try device.makeRenderPipelineState(descriptor: contourDescriptor)
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .lessEqual
        depth.isDepthWriteEnabled = true
        guard let faceDepth = device.makeDepthStencilState(descriptor: depth) else { throw Failure.allocation }
        self.faceDepth = faceDepth
        depth.isDepthWriteEnabled = false
        guard let edgeDepth = device.makeDepthStencilState(descriptor: depth),
              let axes = Self.buffer(device, values: Self.datumAxes) else { throw Failure.allocation }
        depth.depthCompareFunction = .always
        guard let diagnosticDepth = device.makeDepthStencilState(descriptor: depth) else { throw Failure.allocation }
        self.diagnosticDepth = diagnosticDepth
        self.edgeDepth = edgeDepth
        self.axes = axes
    }

    func setMesh(_ mesh: DisplayMesh?) throws {
        try setMeshes(mesh.map { [$0] } ?? [])
    }

    func setMeshes(_ meshes: [DisplayMesh], colors: [SIMD3<Float>?] = [], light: Bool = false) throws {
        guard !meshes.isEmpty else {
            vertices = nil
            indices = nil
            edges = nil
            tangentEdges = nil
            indexCount = 0
            edgeVertexCount = 0
            ranges = []
            origins[OriginBatch.bodies.rawValue] = []
            selectedFaces = []
            return
        }
        let neutral = Self.neutralBodyColor(light: light)
        var surface: [Vertex] = []
        var triangles: [UInt32] = []
        var wire: [Vertex] = []
        var tangentWire: [Vertex] = []
        var bodyRanges: [BodyRanges] = []
        var grid = GridOrigins()
        for (index, mesh) in meshes.enumerated() {
            let color = colors.indices.contains(index) ? colors[index] ?? neutral : neutral
            guard surface.count <= Int(UInt32.max) - mesh.vertices.count else { throw Failure.allocation }
            let offset = UInt32(surface.count)
            let triangleStart = triangles.count
            let edgeStart = wire.count
            surface += mesh.vertices.map { grid.vertex($0.position, relativeTo: mesh.origin, normal: $0.normal, color: color) }
            triangles += mesh.indices.map { $0 + offset }
            for edge in mesh.edges where edge.role != .seam {
                mesh.forEachDisplaySegment(of: edge) { a, b in
                    let first = grid.vertex(a, relativeTo: mesh.origin, color: .zero)
                    let second = grid.vertex(b, relativeTo: mesh.origin, color: .zero)
                    if edge.role == .feature {
                        wire.append(first)
                        wire.append(second)
                    } else {
                        tangentWire.append(first)
                        tangentWire.append(second)
                    }
                }
            }
            bodyRanges.append(BodyRanges(surface: triangleStart..<triangles.count, edges: edgeStart..<wire.count,
                                         faces: Self.faceRanges(mesh.faceKeys, start: triangleStart)))
        }
        guard let vertexBuffer = Self.buffer(device, values: surface),
              let indexBuffer = Self.buffer(device, values: triangles) else { throw Failure.allocation }
        let edgeBuffer = Self.buffer(device, values: wire)
        let tangentBuffer = Self.buffer(device, values: tangentWire)
        if (!wire.isEmpty && edgeBuffer == nil) || (!tangentWire.isEmpty && tangentBuffer == nil) {
            throw Failure.allocation
        }
        vertices = vertexBuffer
        indices = indexBuffer
        edges = edgeBuffer
        tangentEdges = tangentBuffer.map { Overlay(buffer: $0, count: tangentWire.count, primitive: .line) }
        indexCount = triangles.count
        edgeVertexCount = wire.count
        ranges = bodyRanges
        origins[OriginBatch.bodies.rawValue] = grid.origins
        selectedFaces = []
    }

    private static func faceRanges(_ keys: [UInt32], start: Int) -> [UInt32: [Range<Int>]] {
        guard let first = keys.first else { return [:] }
        var result: [UInt32: [Range<Int>]] = [:]
        var key = first
        var lower = start
        for (index, next) in keys.enumerated() where next != key {
            let upper = start + index * 3
            result[key, default: []].append(lower..<upper)
            key = next
            lower = upper
        }
        result[key, default: []].append(lower..<(start + keys.count * 3))
        return result
    }

    func setOrbitFixture(_ fixture: OrbitFixture) throws {
        guard let vertices = Self.buffer(device, values: fixture.vertices),
              let indices = Self.buffer(device, values: fixture.indices) else { throw Failure.allocation }
        self.vertices = vertices
        self.indices = indices
        indexCount = fixture.indices.count
        edges = nil
        tangentEdges = nil
        edgeVertexCount = 0
        ranges = []
        origins[OriginBatch.bodies.rawValue] = [.zero]
        selectedFaces = []
    }

    func setSketchPaths(_ paths: [ViewportSketchPath], profile: CADID? = nil, axis: CADID? = nil,
                        invalid: Set<String> = [], sweepPath: Set<ViewportSketchPath.Reference> = [],
                        selectedContours: Set<ViewportSketchPath.Reference> = [],
                        pickableContours: Set<ViewportSketchPath.Reference> = [],
                        layout: [ViewportSketchPath] = [], light: Bool = false) throws {
        let color = light ? SIMD3<Float>(0.15, 0.39, 0.92) : SIMD3<Float>(0.22, 0.74, 0.97)
        let selected = light ? SIMD3<Float>(0.04, 0.20, 0.69) : SIMD3<Float>(0.67, 0.94, 1)
        let construction = light ? SIMD3<Float>(0.58, 0.31, 0.08) : SIMD3<Float>(0.76, 0.53, 0.21)
        let activeAxis = light ? SIMD3<Float>(0.44, 0.20, 0.02) : SIMD3<Float>(1, 0.79, 0.37)
        let error = light ? SIMD3<Float>(0.78, 0.06, 0.21) : SIMD3<Float>(0.99, 0.34, 0.46)
        var lines: [Vertex] = [], diagnostics: [Vertex] = []
        var grid = GridOrigins()
        func append(_ path: ViewportSketchPath, tint: SIMD3<Float>, into vertices: inout [Vertex]) {
            for span in path.spans {
                guard let origin = span.first else { continue }
                for (start, end) in zip(span, span.dropFirst()) {
                    vertices.append(grid.vertex(start - origin, relativeTo: origin, color: tint))
                    vertices.append(grid.vertex(end - origin, relativeTo: origin, color: tint))
                }
            }
        }
        // The layout stays visible when stock covers the sketch plane.
        for path in layout { append(path, tint: activeAxis, into: &diagnostics) }
        for path in paths {
            let item = path.reference
            if invalid.contains(item.entity.description) {
                append(path, tint: error, into: &diagnostics)
            } else if sweepPath.contains(item) || selectedContours.contains(item) {
                append(path, tint: activeAxis, into: &diagnostics)
            } else if pickableContours.contains(item) {
                append(path, tint: color, into: &diagnostics)
            } else {
                let tint = item.isAxis ? (item.entity == axis ? activeAxis : construction) : (item.profile == profile ? selected : color)
                append(path, tint: tint, into: &lines)
            }
        }
        let buffer = Self.buffer(device, values: lines)
        let diagnostic = Self.buffer(device, values: diagnostics)
        guard lines.isEmpty || buffer != nil, diagnostics.isEmpty || diagnostic != nil else { throw Failure.allocation }
        sketchLines = buffer
        sketchVertexCount = lines.count
        origins[OriginBatch.sketches.rawValue] = grid.origins
        profileDiagnostic = diagnostic.map { Overlay(buffer: $0, count: diagnostics.count, primitive: .line) }
    }

    func setSelection(_ picks: [SceneDocument.Pick], in bodies: [EvaluatedBody], light: Bool, increasedContrast: Bool,
                      inspectedEdge: SceneDocument.Pick? = nil) throws {
        if picks.isEmpty && inspectedEdge == nil {
            selection = []
            origins[OriginBatch.selection.rawValue] = []
            selectedFaces = []
            return
        }
        let tint: SIMD3<Float> = if increasedContrast { light ? SIMD3(repeating: 0.02) : SIMD3(repeating: 1) }
        else if light { SIMD3(0.09, 0.35, 0.82) }
        else { SIMD3(0.23, 0.84, 1) }
        let inspectedTint: SIMD3<Float> = light ? SIMD3(0.54, 0.22, 0.02) : SIMD3(1, 0.76, 0.26)
        let picked = Dictionary(grouping: picks, by: \.version)
        var faces: [Range<Int>] = [], lines: [Vertex] = [], points: [Vertex] = []
        var grid = GridOrigins()
        for (index, body) in bodies.enumerated() {
            let matches = picked[body.version] ?? []
            let inspectedOrdinal = inspectedEdge?.version == body.version ? inspectedEdge?.meshOrdinal : nil
            guard !matches.isEmpty || inspectedOrdinal != nil else { continue }
            let mesh = body.scene.mesh
            func ordinals(for kind: SceneDocument.Pick.Kind, references: [UInt32: String]) -> Set<UInt32> {
                let inputs = matches.filter { $0.kind == kind }
                let keys = Set(inputs.map(\.key))
                let transient = Set(inputs.filter { $0.key.isEmpty }.compactMap(\.meshOrdinal))
                return references.reduce(into: transient) { ordinals, entry in
                    if keys.contains(entry.value) { ordinals.insert(entry.key) }
                }
            }
            let facesPicked = ordinals(for: .face, references: mesh.faceReferences)
            let edgesPicked = ordinals(for: .edge, references: mesh.edgeReferences)
            let verticesPicked = ordinals(for: .vertex, references: mesh.vertexReferences)
            if ranges.indices.contains(index) {
                for ordinal in facesPicked { faces += ranges[index].faces[ordinal] ?? [] }
            }
            if !edgesPicked.isEmpty || inspectedOrdinal != nil {
                for edge in mesh.edges where edgesPicked.contains(edge.key) || edge.key == inspectedOrdinal {
                    let edgeTint = edge.key == inspectedOrdinal ? inspectedTint : tint
                    mesh.forEachDisplaySegment(of: edge) { first, second in
                        lines.append(grid.vertex(first, relativeTo: mesh.origin, color: edgeTint))
                        lines.append(grid.vertex(second, relativeTo: mesh.origin, color: edgeTint))
                    }
                }
            }
            if !verticesPicked.isEmpty {
                for (index, point) in mesh.corners.enumerated()
                where verticesPicked.contains(UInt32(index + 1)) {
                    points.append(grid.vertex(point, relativeTo: mesh.origin, color: tint))
                }
            }
        }
        let overlays: [(MTLPrimitiveType, [Vertex])] = [(.line, lines), (.point, points)]
        selection = try overlays.compactMap { primitive, vertices in
            guard !vertices.isEmpty else { return nil }
            guard let buffer = Self.buffer(device, values: vertices) else { throw Failure.allocation }
            return Overlay(buffer: buffer, count: vertices.count, primitive: primitive)
        }
        origins[OriginBatch.selection.rawValue] = grid.origins
        selectedFaces = faces.sorted { $0.lowerBound < $1.lowerBound }
        selectionTint = tint
    }

    func setSection(_ section: ViewportSectionGeometry?) throws {
        sectionFill = nil
        sectionOutline = nil
        sectionRanges = [:]
        origins[OriginBatch.section.rawValue] = []
        guard let section else { return }
        var triangles: [Vertex] = []
        var outlines: [Vertex] = []
        var grid = GridOrigins()
        for surface in section.surfaces {
            let mesh = surface.mesh
            let fillStart = triangles.count, outlineStart = outlines.count
            triangles += mesh.indices.map { grid.vertex(mesh.vertices[Int($0)].position, relativeTo: mesh.origin, color: .zero) }
            for edge in mesh.edges {
                for index in edge.points.dropLast() {
                    outlines.append(grid.vertex(mesh.edgePoints[index], relativeTo: mesh.origin, color: .zero))
                    outlines.append(grid.vertex(mesh.edgePoints[index + 1], relativeTo: mesh.origin, color: .zero))
                }
            }
            sectionRanges[surface.body] = (fillStart..<triangles.count, outlineStart..<outlines.count)
        }
        func overlay(_ vertices: [Vertex], as primitive: MTLPrimitiveType) throws -> Overlay? {
            guard !vertices.isEmpty else { return nil }
            guard let buffer = Self.buffer(device, values: vertices) else { throw Failure.allocation }
            return Overlay(buffer: buffer, count: vertices.count, primitive: primitive)
        }
        let fill = try overlay(triangles, as: .triangle)
        let outline = try overlay(outlines, as: .line)
        sectionFill = fill
        sectionOutline = outline
        origins[OriginBatch.section.rawValue] = grid.origins
    }

    func setHolePlacementGuide(_ placement: HolePlacementGuide?, light: Bool) {
        let color: SIMD3<Float> = light ? SIMD3(0.46, 0.20, 0.03) : SIMD3(1, 0.78, 0.32)
        let orbitColor: SIMD3<Float> = light ? SIMD3(0.54, 0.39, 0.16) : SIMD3(0.73, 0.51, 0.18)
        let referenceColor: SIMD3<Float> = light ? SIMD3(0.07, 0.35, 0.53) : SIMD3(0.39, 0.78, 1)
        let outlines = placement?.lines ?? []
        let orbit = placement?.orbitLines ?? []
        let reference = placement?.referenceOriginLines ?? []
        let omitted = placement?.omittedLines ?? []
        let omittedColor: SIMD3<Float> = light ? SIMD3(0.31, 0.36, 0.42) : SIMD3(0.62, 0.68, 0.74)
        guard let origin = outlines.first ?? orbit.first else {
            holePlacement = nil
            origins[OriginBatch.holeGuide.rawValue] = []
            return
        }
        var grid = GridOrigins()
        var vertices = orbit.map { grid.vertex($0 - origin, relativeTo: origin, color: orbitColor) }
        vertices += outlines.map { grid.vertex($0 - origin, relativeTo: origin, color: color) }
        vertices += reference.map { grid.vertex($0 - origin, relativeTo: origin, color: referenceColor) }
        vertices += omitted.map { grid.vertex($0 - origin, relativeTo: origin, color: omittedColor) }
        holePlacement = Self.buffer(device, values: vertices).map {
            Overlay(buffer: $0, count: vertices.count, primitive: .line)
        }
        origins[OriginBatch.holeGuide.rawValue] = grid.origins
    }

    func setInterference(_ mesh: DisplayMesh?, light: Bool) {
        interference = nil
        origins[OriginBatch.interference.rawValue] = []
        guard let mesh else { return }
        let color: SIMD3<Float> = light ? SIMD3(0.68, 0.08, 0.22) : SIMD3(1, 0.33, 0.47)
        var grid = GridOrigins()
        var vertices: [Vertex] = []
        for edge in mesh.edges {
            for index in edge.points.dropLast() {
                vertices.append(grid.vertex(mesh.edgePoints[index], relativeTo: mesh.origin, color: color))
                vertices.append(grid.vertex(mesh.edgePoints[index + 1], relativeTo: mesh.origin, color: color))
            }
        }
        guard let buffer = Self.buffer(device, values: vertices) else { return }
        interference = Overlay(buffer: buffer, count: vertices.count, primitive: .line)
        origins[OriginBatch.interference.rawValue] = grid.origins
    }

    func setDatums(_ planes: [ViewportDatum], guide: ViewportPlaneGuide? = nil, light: Bool) {
        var fills: [Vertex] = []
        var outlines: [Vertex] = []
        var planeOrigins: [SIMD3<Double>] = [.zero]
        interiorPlane = []
        for plane in planes {
            let corners = plane.corners
            let color = plane.tint * (light ? 0.72 : 1)
            fills += [0, 1, 2, 0, 2, 3].map { Vertex(corners[$0], color: color, opacity: 0.18) }
            outlines += [0, 1, 1, 2, 2, 3, 3, 0].map { Vertex(corners[$0], color: color, opacity: 0.85) }
        }
        if let guide {
            let corners = guide.cornerOffsets.map { SIMD3<Float>($0) }
            let color = SIMD3<Float>(0.98, 0.68, 0.28) * (light ? 0.72 : 1)
            let originIndex = planeOrigins.count
            planeOrigins.append(guide.frame.origin)
            let face = [0, 1, 2, 0, 2, 3].map { Vertex(corners[$0], color: color, opacity: 0.18, originIndex: originIndex) }
            var border = [0, 1, 1, 2, 2, 3, 3, 0].map { Vertex(corners[$0], color: color, opacity: 0.85, originIndex: originIndex) }
            let size = guide.halfWidth * 0.18
            let x = SIMD3<Float>(guide.frame.xDirection * size)
            let y = SIMD3<Float>(guide.frame.yDirection * size)
            border += [-x, x, -y, y].map { Vertex($0, color: color, originIndex: originIndex) }
            if guide.marksPositiveX {
                let tip = x * 3.5
                let back = tip - x
                border += [.zero, tip, tip, back + y * 0.5, tip, back - y * 0.5].map {
                    Vertex($0, color: color, originIndex: originIndex)
                }
            }
            if guide.showsThroughBodies {
                interiorPlane = datumOverlays(fills: face, outlines: border)
            } else {
                fills += face
                outlines += border
            }
        }
        origins[OriginBatch.planes.rawValue] = planeOrigins
        datums = datumOverlays(fills: fills, outlines: outlines)
    }

    private func datumOverlays(fills: [Vertex], outlines: [Vertex]) -> [Overlay] {
        let batches: [([Vertex], MTLPrimitiveType)] = [(fills, .triangle), (outlines, .line)]
        return batches.compactMap { vertices, primitive in
            Self.buffer(device, values: vertices).map { Overlay(buffer: $0, count: vertices.count, primitive: primitive) }
        }
    }

    func encode(on command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, camera: Camera, aspect: Float,
                blueprintSplit: Double? = nil, section: ViewportSection? = nil, light: Bool = false,
                contourWidth: Int = 1) -> Bool {
        let colorTexture = pass.colorAttachments[0].texture
        let divider = colorTexture.flatMap { ViewportDivider(blueprintSplit, drawableWidth: $0.width)?.column }
        let contourDepth: MTLTexture? = if divider != nil, section == nil, indexCount > 0,
                                           let depth = pass.depthAttachment.texture, depth.usage.contains(.shaderRead) {
            depth
        } else {
            nil
        }
        let originalDepthStore = pass.depthAttachment.storeAction
        if contourDepth != nil { pass.depthAttachment.storeAction = .store }
        let renderEncoder = command.makeRenderCommandEncoder(descriptor: pass)
        if contourDepth != nil { pass.depthAttachment.storeAction = originalDepthStore }
        guard let encoder = renderEncoder else { return false }
        // Keep vertex buffers stable during navigation. Only the small origin
        // palette changes as the camera moves through world space.
        var offsets: [SIMD4<Float>] = []
        var originStarts: [UInt32] = []
        for batch in origins {
            originStarts.append(UInt32(offsets.count))
            for origin in batch {
                offsets.append(SIMD4(SIMD3<Float>(origin - camera.center), 0))
            }
        }
        if offsets.count * MemoryLayout<SIMD4<Float>>.stride <= 4_096 {
            offsets.withUnsafeBytes { bytes in
                // The world batch always contributes the first entry.
                encoder.setVertexBytes(bytes.baseAddress!, length: bytes.count, index: 2)
            }
        } else if let buffer = Self.buffer(device, values: offsets) {
            encoder.setVertexBuffer(buffer, offset: 0, index: 2)
        } else {
            encoder.endEncoding()
            return false
        }
        let sectionEquation = section.map { SIMD4<Float>($0.equation(relativeTo: camera.center)) }
        var transform = camera.matrix(aspect: aspect, relativeTo: camera.center)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        if let texture = colorTexture, let divider {
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: divider, height: texture.height))
            draw(with: encoder, originStarts: originStarts)
            encoder.setScissorRect(MTLScissorRect(x: divider, y: 0, width: texture.width - divider, height: texture.height))
            transform = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
            encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 1)
            let paper: SIMD4<Float> = light ? SIMD4(0.88, 0.92, 0.97, 1) : SIMD4(0.08, 0.14, 0.20, 1)
            let ink: SIMD4<Float> = light ? SIMD4(0.13, 0.31, 0.53, 1) : SIMD4(0.48, 0.75, 0.90, 1)
            draw(with: encoder, originStarts: originStarts, faceColor: paper, edgeColor: ink, section: sectionEquation)
            encoder.endEncoding()
            if let contourDepth {
                encodeBlueprintContour(on: command, color: texture, depth: contourDepth, divider: divider,
                                       width: min(4, max(1, contourWidth)), ink: ink)
            }
        } else {
            draw(with: encoder, originStarts: originStarts, section: sectionEquation)
            encoder.endEncoding()
        }
        return true
    }

    private func encodeBlueprintContour(on command: MTLCommandBuffer, color: MTLTexture, depth: MTLTexture,
                                        divider: Int, width: Int, ink: SIMD4<Float>) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(blueprintContourPipeline)
        encoder.setScissorRect(MTLScissorRect(x: divider, y: 0, width: color.width - divider, height: color.height))
        encoder.setFragmentTexture(depth, index: 0)
        var ink = ink
        encoder.setFragmentBytes(&ink, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        var dividerAndWidth = SIMD2(Int32(divider), Int32(width))
        encoder.setFragmentBytes(&dividerAndWidth, length: MemoryLayout<SIMD2<Int32>>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func draw(with encoder: MTLRenderCommandEncoder, originStarts: [UInt32], faceColor: SIMD4<Float> = .zero,
                      edgeColor: SIMD4<Float> = .zero, section: SIMD4<Float>? = nil) {
        let style = bodyAppearance
        let targetTint: SIMD3<Float> = style.light ? SIMD3(0.15, 0.39, 0.92) : SIMD3(0.22, 0.74, 0.97)
        let toolTint: SIMD3<Float> = style.light ? SIMD3(0.67, 0.32, 0.02) : SIMD3(0.96, 0.62, 0.10)
        // Keep coplanar faces visually identical during interference inspection.
        let surfaceColor = style.checkingInterference && faceColor.w == 0
            ? SIMD4(Self.neutralBodyColor(light: style.light), -1) : faceColor
        let validIndices = IndexSet(integersIn: ranges.indices)
        var selected = style.selectedBodies.intersection(validIndices)
        if let tool = style.tool { selected.remove(tool) }
        var accents: [(bodies: Range<Int>, tint: SIMD3<Float>)] = selected.rangeView.map { ($0, targetTint) }
        if let tool = style.tool, ranges.indices.contains(tool) {
            accents.append((tool..<tool + 1, toolTint))
            accents.sort { $0.bodies.lowerBound < $1.bodies.lowerBound }
        }
        func color(_ value: SIMD4<Float>) {
            var value = value
            encoder.setFragmentBytes(&value, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        }
        func sectionPlane(_ equation: SIMD4<Float>) {
            var equation = equation
            encoder.setFragmentBytes(&equation, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        }
        func useOrigins(_ batch: OriginBatch) {
            var start = originStarts[batch.rawValue]
            encoder.setVertexBytes(&start, length: MemoryLayout<UInt32>.stride, index: 3)
        }
        func lineDepthOffset(_ amount: Float) {
            var amount = amount
            encoder.setVertexBytes(&amount, length: MemoryLayout<Float>.stride, index: 4)
        }
        sectionPlane(section ?? .zero)
        lineDepthOffset(0)
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        encoder.setDepthStencilState(faceDepth)
        if let vertices, let indices {
            useOrigins(.bodies)
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            func triangles(_ range: Range<Int>, color tint: SIMD4<Float>) {
                guard !range.isEmpty else { return }
                color(tint)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                              indexBuffer: indices, indexBufferOffset: range.lowerBound * MemoryLayout<UInt32>.stride)
            }
            func faces(_ range: Range<Int>, color tint: SIMD4<Float>) {
                var start = range.lowerBound
                for selected in selectedFaces {
                    if selected.upperBound <= start { continue }
                    if selected.lowerBound >= range.upperBound { break }
                    let lower = max(start, selected.lowerBound)
                    let upper = min(range.upperBound, selected.upperBound)
                    triangles(start..<lower, color: tint)
                    triangles(lower..<upper, color: SIMD4(selectionTint, -1))
                    start = upper
                }
                triangles(start..<range.upperBound, color: tint)
            }
            let faceAccents: [(range: Range<Int>, tint: SIMD4<Float>)]
            if !style.changedBodies.isEmpty {
                let reviewColor: SIMD4<Float>
                if faceColor.w == 0 {
                    reviewColor = SIMD4(0.89, 0.67, 0.36, -1)
                } else {
                    reviewColor = style.light ? SIMD4(0.98, 0.86, 0.65, 1) : SIMD4(0.37, 0.26, 0.14, 1)
                }
                // A run of changed bodies shares one draw, including large patterns.
                faceAccents = style.changedBodies.intersection(validIndices).rangeView.map { run in
                    (ranges[run.lowerBound].surface.lowerBound..<ranges[run.upperBound - 1].surface.upperBound, reviewColor)
                }
            } else if style.showingRoles && !style.checkingInterference && faceColor.w == 0 {
                faceAccents = accents.map { run in
                    (ranges[run.bodies.lowerBound].surface.lowerBound..<ranges[run.bodies.upperBound - 1].surface.upperBound,
                     SIMD4(run.tint, -0.35))
                }
            } else {
                faceAccents = []
            }
            // Preserve body order so coincident surfaces use the same depth tie rule.
            var start = 0
            for (range, tint) in faceAccents {
                faces(start..<range.lowerBound, color: surfaceColor)
                faces(range, color: tint)
                start = range.upperBound
            }
            faces(start..<indexCount, color: surfaceColor)
            if style.showsTangentEdges, let tangentEdges {
                let tangentColor: SIMD4<Float> = if edgeColor.w > 0 {
                    style.light ? SIMD4(0.38, 0.52, 0.66, 1) : SIMD4(0.29, 0.46, 0.57, 1)
                } else {
                    style.light ? SIMD4(0.44, 0.52, 0.58, 1) : SIMD4(0.24, 0.33, 0.39, 1)
                }
                color(tangentColor)
                encoder.setDepthStencilState(edgeDepth)
                // Lines and their adjacent triangles can sample depth at different points within a pixel.
                lineDepthOffset(0.0005)
                encoder.setVertexBuffer(tangentEdges.buffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: tangentEdges.count)
                lineDepthOffset(0)
            }
            if let edges {
                let outline: SIMD4<Float> = style.increasedContrast ? SIMD4(0.015, 0.015, 0.015, 1) : SIMD4(0.07, 0.17, 0.22, 1)
                color(edgeColor.w > 0 ? edgeColor : outline)
                encoder.setDepthStencilState(edgeDepth)
                encoder.setDepthBias(-0.00008, slopeScale: 0, clamp: 0)
                encoder.setVertexBuffer(edges, offset: 0, index: 0)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: edgeVertexCount)
            }
        } else {
            useOrigins(.world)
            color(.zero)
            encoder.setVertexBuffer(axes, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: Self.datumAxes.count)
        }
        if section != nil, let sectionFill {
            useOrigins(.section)
            sectionPlane(.zero)
            let focus = focusedSectionBody.flatMap { sectionRanges[$0] }
            func drawCap(_ overlay: Overlay, range: Range<Int>?, base: SIMD4<Float>, highlight: SIMD4<Float>) {
                encoder.setVertexBuffer(overlay.buffer, offset: 0, index: 0)
                func draw(_ indices: Range<Int>) {
                    guard !indices.isEmpty else { return }
                    encoder.drawPrimitives(type: overlay.primitive, vertexStart: indices.lowerBound, vertexCount: indices.count)
                }
                color(base)
                if let range, !range.isEmpty {
                    draw(0..<range.lowerBound)
                    draw(range.upperBound..<overlay.count)
                    color(highlight)
                    draw(range)
                } else {
                    draw(0..<overlay.count)
                }
            }
            encoder.setDepthStencilState(faceDepth)
            encoder.setDepthBias(-0.00001, slopeScale: 0, clamp: 0)
            drawCap(sectionFill, range: focus?.fill, base: SIMD4(0.91, 0.72, 0.45, 2), highlight: SIMD4(0.44, 0.83, 0.94, 2))
            if let sectionOutline {
                encoder.setDepthStencilState(edgeDepth)
                encoder.setDepthBias(-0.00008, slopeScale: 0, clamp: 0)
                drawCap(sectionOutline, range: focus?.outline, base: SIMD4(0.38, 0.23, 0.11, 1), highlight: SIMD4(0.04, 0.32, 0.55, 1))
            }
            sectionPlane(section ?? .zero)
        }
        if !datums.isEmpty || !interiorPlane.isEmpty {
            useOrigins(.planes)
            encoder.setRenderPipelineState(datumPipeline)
            encoder.setDepthStencilState(edgeDepth)
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            sectionPlane(.zero)
            color(.zero)
            for overlay in datums {
                encoder.setVertexBuffer(overlay.buffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: overlay.primitive, vertexStart: 0, vertexCount: overlay.count)
            }
            if !interiorPlane.isEmpty {
                encoder.setDepthStencilState(diagnosticDepth)
                for overlay in interiorPlane {
                    encoder.setVertexBuffer(overlay.buffer, offset: 0, index: 0)
                    encoder.drawPrimitives(type: overlay.primitive, vertexStart: 0, vertexCount: overlay.count)
                }
            }
            encoder.setRenderPipelineState(pipeline)
            sectionPlane(section ?? .zero)
        }
        if let sketchLines {
            useOrigins(.sketches)
            color(.zero)
            encoder.setDepthStencilState(edgeDepth)
            encoder.setDepthBias(-0.00008, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(sketchLines, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: sketchVertexCount)
        }
        if let edges, !accents.isEmpty {
            useOrigins(.bodies)
            encoder.setDepthStencilState(edgeDepth)
            encoder.setDepthBias(-0.00008, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(edges, offset: 0, index: 0)
            for (run, tint) in accents {
                let range = ranges[run.lowerBound].edges.lowerBound..<ranges[run.upperBound - 1].edges.upperBound
                guard !range.isEmpty else { continue }
                color(style.increasedContrast ? SIMD4(repeating: 1) : SIMD4(tint, 1))
                encoder.drawPrimitives(type: .line, vertexStart: range.lowerBound, vertexCount: range.count)
            }
        }
        color(.zero)
        if let holePlacement {
            useOrigins(.holeGuide)
            encoder.setDepthStencilState(edgeDepth)
            encoder.setDepthBias(-0.00012, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(holePlacement.buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: holePlacement.count)
        }
        if !selection.isEmpty {
            useOrigins(.selection)
            encoder.setDepthStencilState(edgeDepth)
            encoder.setDepthBias(-0.00012, slopeScale: 0, clamp: 0)
            for overlay in selection {
                encoder.setVertexBuffer(overlay.buffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: overlay.primitive, vertexStart: 0, vertexCount: overlay.count)
            }
        }
        if let interference {
            // The common solid can sit inside both operands; show its edges through them.
            useOrigins(.interference)
            encoder.setDepthStencilState(diagnosticDepth)
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(interference.buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: interference.count)
        }
        if let profileDiagnostic {
            useOrigins(.sketches)
            encoder.setDepthStencilState(diagnosticDepth)
            encoder.setVertexBuffer(profileDiagnostic.buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: profileDiagnostic.count)
        }
    }

    private static func buffer<T>(_ device: MTLDevice, values: [T]) -> MTLBuffer? {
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
