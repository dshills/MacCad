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
        case world, bodies, sketches, selection, section, holeGuide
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
        var changedBodies = IndexSet()
        var increasedContrast = false
        var light = false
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
    private let faceDepth: MTLDepthStencilState
    private let edgeDepth: MTLDepthStencilState
    private let diagnosticDepth: MTLDepthStencilState
    private let axes: MTLBuffer
    private var vertices: MTLBuffer?
    private var indices: MTLBuffer?
    private var edges: MTLBuffer?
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
    private var profileDiagnostic: Overlay?
    private var sectionFill: Overlay?
    private var sectionOutline: Overlay?
    private var datums: [Overlay] = []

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
        let color = descriptor.colorAttachments[0]!
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        datumPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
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
            indexCount = 0
            edgeVertexCount = 0
            ranges = []
            origins[OriginBatch.bodies.rawValue] = []
            selectedFaces = []
            return
        }
        let neutral = light ? SIMD3<Float>(0.55, 0.66, 0.74) : SIMD3<Float>(0.60, 0.69, 0.76)
        var surface: [Vertex] = []
        var triangles: [UInt32] = []
        var wire: [Vertex] = []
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
            for edge in mesh.edges where edge.points.count >= 2 {
                for point in edge.points.dropLast() {
                    wire.append(grid.vertex(mesh.edgePoints[point], relativeTo: mesh.origin, color: .zero))
                    wire.append(grid.vertex(mesh.edgePoints[point + 1], relativeTo: mesh.origin, color: .zero))
                }
            }
            bodyRanges.append(BodyRanges(surface: triangleStart..<triangles.count, edges: edgeStart..<wire.count,
                                         faces: Self.faceRanges(mesh.faceKeys, start: triangleStart)))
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
        edgeVertexCount = 0
        ranges = []
        origins[OriginBatch.bodies.rawValue] = [.zero]
        selectedFaces = []
    }

    func setSketchPaths(_ paths: [ViewportSketchPath], profile: CADID? = nil, axis: CADID? = nil,
                        invalid: Set<String> = [], light: Bool = false) throws {
        let color = light ? SIMD3<Float>(0.15, 0.39, 0.92) : SIMD3<Float>(0.22, 0.74, 0.97)
        let selected = light ? SIMD3<Float>(0.04, 0.20, 0.69) : SIMD3<Float>(0.67, 0.94, 1)
        let construction = light ? SIMD3<Float>(0.58, 0.31, 0.08) : SIMD3<Float>(0.76, 0.53, 0.21)
        let activeAxis = light ? SIMD3<Float>(0.44, 0.20, 0.02) : SIMD3<Float>(1, 0.79, 0.37)
        let error = light ? SIMD3<Float>(0.78, 0.06, 0.21) : SIMD3<Float>(0.99, 0.34, 0.46)
        var lines: [Vertex] = [], diagnostics: [Vertex] = []
        var grid = GridOrigins()
        for path in paths {
            let item = path.reference
            let rejected = invalid.contains(item.entity.description)
            let tint = if rejected { error }
            else if item.isAxis { item.entity == axis ? activeAxis : construction }
            else { item.profile == profile ? selected : color }
            for span in path.spans {
                guard let origin = span.first else { continue }
                for (start, end) in zip(span, span.dropFirst()) {
                    let first = grid.vertex(start - origin, relativeTo: origin, color: tint)
                    let last = grid.vertex(end - origin, relativeTo: origin, color: tint)
                    if rejected {
                        diagnostics.append(first)
                        diagnostics.append(last)
                    } else {
                        lines.append(first)
                        lines.append(last)
                    }
                }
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

    func setSelection(_ picks: [SceneDocument.Pick], in bodies: [EvaluatedBody], light: Bool, increasedContrast: Bool) throws {
        if picks.isEmpty {
            selection = []
            origins[OriginBatch.selection.rawValue] = []
            selectedFaces = []
            return
        }
        let tint: SIMD3<Float> = if increasedContrast { light ? SIMD3(repeating: 0.02) : SIMD3(repeating: 1) }
        else if light { SIMD3(0.09, 0.35, 0.82) }
        else { SIMD3(0.23, 0.84, 1) }
        let picked = Dictionary(grouping: picks, by: \.version)
        var faces: [Range<Int>] = [], lines: [Vertex] = [], points: [Vertex] = []
        var grid = GridOrigins()
        for (index, body) in bodies.enumerated() {
            guard let matches = picked[body.version] else { continue }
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
            if !edgesPicked.isEmpty {
                for edge in mesh.edges where edgesPicked.contains(edge.key) {
                    for index in edge.points.dropLast() {
                        lines.append(grid.vertex(mesh.edgePoints[index], relativeTo: mesh.origin, color: tint))
                        lines.append(grid.vertex(mesh.edgePoints[index + 1], relativeTo: mesh.origin, color: tint))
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
        origins[OriginBatch.section.rawValue] = []
        guard let section else { return }
        var triangles: [Vertex] = []
        var outlines: [Vertex] = []
        var grid = GridOrigins()
        for surface in section.surfaces {
            let mesh = surface.mesh
            triangles += mesh.indices.map { grid.vertex(mesh.vertices[Int($0)].position, relativeTo: mesh.origin, color: .zero) }
            for edge in mesh.edges {
                for index in edge.points.dropLast() {
                    outlines.append(grid.vertex(mesh.edgePoints[index], relativeTo: mesh.origin, color: .zero))
                    outlines.append(grid.vertex(mesh.edgePoints[index + 1], relativeTo: mesh.origin, color: .zero))
                }
            }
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
        let outlines = placement?.lines ?? []
        let orbit = placement?.orbitLines ?? []
        guard let origin = outlines.first ?? orbit.first else {
            holePlacement = nil
            origins[OriginBatch.holeGuide.rawValue] = []
            return
        }
        var grid = GridOrigins()
        var vertices = orbit.map { grid.vertex($0 - origin, relativeTo: origin, color: orbitColor) }
        vertices += outlines.map { grid.vertex($0 - origin, relativeTo: origin, color: color) }
        holePlacement = Self.buffer(device, values: vertices).map {
            Overlay(buffer: $0, count: vertices.count, primitive: .line)
        }
        origins[OriginBatch.holeGuide.rawValue] = grid.origins
    }

    func setDatums(_ planes: [ViewportDatum], light: Bool) {
        var fills: [Vertex] = []
        var outlines: [Vertex] = []
        for plane in planes {
            let corners = plane.corners
            let color = plane.tint * (light ? 0.72 : 1)
            fills += [0, 1, 2, 0, 2, 3].map { Vertex(corners[$0], color: color, opacity: 0.18) }
            outlines += [0, 1, 1, 2, 2, 3, 3, 0].map { Vertex(corners[$0], color: color, opacity: 0.85) }
        }
        let batches: [([Vertex], MTLPrimitiveType)] = [(fills, .triangle), (outlines, .line)]
        datums = batches.compactMap { vertices, primitive in
            Self.buffer(device, values: vertices).map { Overlay(buffer: $0, count: vertices.count, primitive: primitive) }
        }
    }

    func encode(on command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, camera: Camera, aspect: Float,
                blueprintSplit: Double? = nil, section: ViewportSection? = nil, light: Bool = false) -> Bool {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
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
        let sectionEquation = section?.equation(relativeTo: camera.center)
        var transform = camera.matrix(aspect: aspect, relativeTo: camera.center)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        if let texture = pass.colorAttachments[0].texture,
           let divider = ViewportDivider(blueprintSplit, drawableWidth: texture.width)?.column {
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: divider, height: texture.height))
            draw(with: encoder, originStarts: originStarts)
            encoder.setScissorRect(MTLScissorRect(x: divider, y: 0, width: texture.width - divider, height: texture.height))
            transform = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
            encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 1)
            let paper: SIMD4<Float> = light ? SIMD4(0.88, 0.92, 0.97, 1) : SIMD4(0.08, 0.14, 0.20, 1)
            let ink: SIMD4<Float> = light ? SIMD4(0.13, 0.31, 0.53, 1) : SIMD4(0.48, 0.75, 0.90, 1)
            draw(with: encoder, originStarts: originStarts, faceColor: paper, edgeColor: ink, section: sectionEquation)
        } else {
            draw(with: encoder, originStarts: originStarts, section: sectionEquation)
        }
        encoder.endEncoding()
        return true
    }

    private func draw(with encoder: MTLRenderCommandEncoder, originStarts: [UInt32], faceColor: SIMD4<Float> = .zero,
                      edgeColor: SIMD4<Float> = .zero, section: SIMD4<Float>? = nil) {
        let style = bodyAppearance
        let targetTint: SIMD3<Float> = style.light ? SIMD3(0.15, 0.39, 0.92) : SIMD3(0.22, 0.74, 0.97)
        let toolTint: SIMD3<Float> = style.light ? SIMD3(0.67, 0.32, 0.02) : SIMD3(0.96, 0.62, 0.10)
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
        sectionPlane(section ?? .zero)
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
            } else if style.showingRoles && faceColor.w == 0 {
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
                faces(start..<range.lowerBound, color: faceColor)
                faces(range, color: tint)
                start = range.upperBound
            }
            faces(start..<indexCount, color: faceColor)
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
            color(SIMD4(0.91, 0.72, 0.45, 2))
            encoder.setDepthStencilState(faceDepth)
            encoder.setDepthBias(-0.00001, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(sectionFill.buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: sectionFill.count)
            if let sectionOutline {
                color(SIMD4(0.38, 0.23, 0.11, 1))
                encoder.setDepthStencilState(edgeDepth)
                encoder.setDepthBias(-0.00008, slopeScale: 0, clamp: 0)
                encoder.setVertexBuffer(sectionOutline.buffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: sectionOutline.count)
            }
            sectionPlane(section ?? .zero)
        }
        if !datums.isEmpty {
            useOrigins(.world)
            encoder.setRenderPipelineState(datumPipeline)
            encoder.setDepthStencilState(edgeDepth)
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            sectionPlane(.zero)
            color(.zero)
            for overlay in datums {
                encoder.setVertexBuffer(overlay.buffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: overlay.primitive, vertexStart: 0, vertexCount: overlay.count)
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

    private static let datumAxes: [Vertex] = [
        Vertex(.zero, color: SIMD3(0.90, 0.33, 0.34)), Vertex(SIMD3(18, 0, 0), color: SIMD3(0.90, 0.33, 0.34)),
        Vertex(.zero, color: SIMD3(0.31, 0.75, 0.47)), Vertex(SIMD3(0, 18, 0), color: SIMD3(0.31, 0.75, 0.47)),
        Vertex(.zero, color: SIMD3(0.34, 0.62, 0.98)), Vertex(SIMD3(0, 0, 18), color: SIMD3(0.34, 0.62, 0.98))
    ]
}
