import Foundation
import CoreGraphics
import ImageIO
import MacCadCore
import MacCadPersistence
import MacCadSketch
import simd

/// Freeze the committed assembly before leaving the main actor. No camera,
/// viewport offsets or transient motion poses enter the review geometry.
struct ReviewExport: Sendable {
    struct Part: Sendable {
        let label: String
        let mesh: DisplayMesh
        let color: SIMD3<Float>
        let metallic, roughness, opacity: Float
        let decal: StudioDecal?
        let explodedOffset: SIMD3<Double>
    }
    let parts: [Part]

    @MainActor init(_ doc: SceneDocument, bodies: [SceneDocument.ExportScope.Body]) throws {
        let mark = doc.effectiveStudioSettings?.decal
        let offsets = doc.part.package.manifest.explodedView?.offsets ?? [:]
        parts = try bodies.map { item in
            guard let version = doc.part.active[item.id], let body = doc.part.assembledBody(version) else {
                throw SketchError.invalid("Rebuild the assembly before exporting.")
            }
            let preset = item.appearance
            let finish = preset.surface
            return Part(label: item.label, mesh: body.scene.mesh, color: item.displayRGB,
                        metallic: finish?.metallic ?? 0, roughness: finish?.roughness ?? 0.5,
                        opacity: preset.studioOpacity,
                        decal: mark?.body == item.id ? mark : nil, explodedOffset: offsets[item.id] ?? .zero)
        }
    }

    // Additional base-color margin keeps lower-resolution mip levels from
    // smearing ink beyond the image when review viewers clamp edge texels.
    private static let margin = 32

    private struct Surface {
        let name: String
        var positions = [Float](), normals = [Float](), uv = [Float](), indices = [UInt32]()
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        let color: SIMD3<Float>
        let metallic, roughness, opacity: Float

        init(_ part: Part, placement: StudioDecalPlacement?, anchor: SIMD3<Double>) throws {
            let mesh = part.mesh
            name = part.label + (placement == nil ? "" : " • Decal")
            metallic = part.metallic
            roughness = part.roughness
            opacity = part.opacity
            func linear(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            color = SIMD3(linear(part.color.x), linear(part.color.y), linear(part.color.z))
            if part.decal == nil {
                positions.reserveCapacity(mesh.vertices.count * 3)
                normals.reserveCapacity(mesh.vertices.count * 3)
                indices.reserveCapacity(mesh.indices.count)
            }
            var remap = [UInt32](repeating: .max, count: mesh.vertices.count)
            let marked = part.decal.flatMap { mesh.faceOrdinal(for: mesh.preferredFaceReference($0.reference)) }
            for (tri, key) in mesh.faceKeys.enumerated() where (marked == key) == (placement != nil) {
                if tri % 4096 == 0 { try Task.checkCancellation() }
                for i in tri * 3 ..< tri * 3 + 3 {
                    let index = Int(mesh.indices[i])
                    if remap[index] == .max {
                        remap[index] = UInt32(positions.count / 3)
                        let vertex = mesh.vertices[index]
                        let world = vertex.position + mesh.origin - anchor
                        let p = SIMD3<Float>(SIMD3(world.x, world.z, -world.y) * 0.001)
                        let n = normalize(vertex.normal)
                        guard p.x.isFinite, p.y.isFinite, p.z.isFinite, n.x.isFinite, n.y.isFinite, n.z.isFinite else {
                            throw SketchError.invalid("Rebuild the body to repair its display mesh.")
                        }
                        low = simd_min(low, p)
                        high = simd_max(high, p)
                        positions.append(p.x); positions.append(p.y); positions.append(p.z)
                        normals.append(n.x); normals.append(n.z); normals.append(-n.y)
                        if let placement, let mark = part.decal {
                            let local = SIMD4(SIMD3<Float>(vertex.position), 1)
                            let pad = Float(ReviewExport.margin)
                            let w = Float(mark.width), h = Float(mark.height)
                            uv.append((dot(local, placement.u) * w + pad) / (w + 2 * pad))
                            uv.append((dot(local, placement.v) * h + pad) / (h + 2 * pad))
                        }
                    }
                    indices.append(remap[index])
                }
            }
        }
    }

    /// MOD-171. Translate the assembly as a unit before converting to Float.
    /// Floor contact is the lowest displayed vertex, not the construction origin.
    func tabletopAnchor() throws -> SIMD3<Double> {
        var lo = SIMD3<Double>(repeating:.infinity), hi = -lo
        for part in parts {
            try Task.checkCancellation()
            let mesh = part.mesh
            for i in mesh.indices {
                let point = mesh.vertices[Int(i)].position + mesh.origin
                lo = simd_min(lo,point); hi = simd_max(hi,point)
            }
        }
        guard lo.x.isFinite, lo.y.isFinite, lo.z.isFinite else { throw SketchError.invalid("Select a visible solid for AR.") }
        return [(lo.x+hi.x)/2,(lo.y+hi.y)/2,lo.z]
    }

    func write(to url: URL, format: String, title: String = "MacCad", tabletop: Bool = false) throws {
        let anchor = tabletop ? try tabletopAnchor() : .zero
        let interactive = format == "html"
        if interactive && parts.count > 10_000 { throw SketchError.invalid("Choose at most 10,000 solids for interactive review.") }
        var glb = GLB(), layer = Data("""
        #usda 1.0
        (
            defaultPrim = "Assembly"
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Xform "Assembly" {

        """.utf8)
        var texture: Data?
        var index = 0, vertices = 0, triangles = 0
        for (partIndex, part) in parts.enumerated() {
            try Task.checkCancellation()
            vertices += part.mesh.vertices.count
            triangles += part.mesh.indices.count / 3
            guard vertices <= 3_000_000, triangles <= 5_000_000 else {
                throw SketchError.invalid("Choose fewer bodies for this review export.")
            }
            var groups: [StudioDecalPlacement?] = [nil]
            if let decal = part.decal {
                guard let placement = StudioDecalPlacement(decal, mesh: part.mesh) else {
                    throw SketchError.invalid("Replace or remove the unavailable decal before exporting.")
                }
                texture = try Self.composite(decal, over: part.color)
                groups.append(placement)
            }
            for group in groups {
                let surface = try Surface(part, placement: group, anchor:anchor)
                guard !surface.indices.isEmpty else { continue }
                if interactive || format == "glb" {
                    glb.add(surface)
                    if interactive {
                        let v = part.explodedOffset * 0.001
                        glb.nodes[index]["extras"] = ["part": partIndex, "offset": [v.x, v.z, -v.y]] as GLB.Object
                    }
                }
                else { try Self.append(surface, index: index, to: &layer) }
                index += 1
            }
        }
        guard index > 0 else { throw SketchError.invalid("Choose at least one solid for review.") }
        if interactive || format == "glb" {
            let file = try glb.encode(texture: texture, title: interactive ? title : nil)
            if interactive { try Self.writeHTML(file, to: url) }
            else { try file.write(to: url, options: .withoutOverwriting) }
        }
        else {
            layer.append(contentsOf: "}\n".utf8)
            try USDZArchive.write(to: url, layer: layer, texture: texture)
        }
    }

    /// Encode all user-supplied strings inside the GLB. No labels, filenames,
    /// or model bytes are interpolated into executable JavaScript or markup.
    private static func writeHTML(_ file: Data, to url: URL) throws {
        guard file.count <= 144 * 1024 * 1024 else {
            throw SketchError.invalid("Choose fewer solids to keep the interactive file under 192 MiB of encoded model data.")
        }
        guard let resource = Bundle.main.url(forResource: "ReviewExplorer", withExtension: "html") else {
            throw SketchError.invalid("The interactive review template is missing.")
        }
        let template = try String(contentsOf: resource, encoding: .utf8)
            .replacingOccurrences(of: "__NONCE__", with: UUID().uuidString)
            .components(separatedBy: "__MODEL_GLB__")
        guard template.count == 2 else { throw SketchError.invalid("Cannot read the interactive review template.") }
        var page = Data(template[0].utf8)
        page.reserveCapacity(file.count * 4 / 3 + 48_000)
        let chunk = 3 * 1024 * 1024
        for start in stride(from: 0, to: file.count, by: chunk) {
            try Task.checkCancellation()
            page.append(file[start..<min(start + chunk, file.count)].base64EncodedData())
        }
        page.append(contentsOf: template[1].utf8)
        try Task.checkCancellation()
        try page.write(to: url, options: .withoutOverwriting)
    }

    private static func composite(_ mark: StudioDecal, over color: SIMD3<Float>) throws -> Data {
        let width = mark.width + 2 * margin, height = mark.height + 2 * margin
        var data = Data(count: width * height * 4)
        let row = mark.width * 4
        for y in 0..<mark.height {
            let index = ((margin + y) * width + margin) * 4
            data.replaceSubrange(index..<(index + row), with: mark.pixels[y * row ..< (y + 1) * row])
        }
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: bytes.count, by: 4) {
                let ink = Float(mark.opacity / 100)
                let remaining = 255 - ink * Float(bytes[i+3])
                for c in 0..<3 {
                    bytes[i+c] = UInt8(clamping: Int((ink * Float(bytes[i+c]) + remaining * color[c]).rounded()))
                }
                bytes[i+3] = 255
            }
        }
        let png = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else {
            throw SketchError.invalid("Cannot encode the decal.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw SketchError.invalid("Cannot finish the decal.") }
        return png as Data
    }

    private struct GLB {
        typealias Object = [String: Any]
        var binary = Data()
        var views = [Object](), accessors = [Object](), nodes = [Object](), meshes = [Object](), materials = [Object]()

        mutating func buffer(_ bytes: UnsafeRawBufferPointer) -> Int {
            views.append(["buffer": 0, "byteOffset": binary.count, "byteLength": bytes.count])
            binary.append(contentsOf: bytes)
            while binary.count % 4 != 0 { binary.append(0) }
            return views.count - 1
        }

        mutating func accessor<T>(_ values: [T], width: Int, bounds: Object = [:]) -> Int {
            var info = bounds
            info["bufferView"] = values.withUnsafeBytes { buffer($0) }
            info["componentType"] = T.self == UInt32.self ? 5125 : 5126
            info["count"] = values.count / width
            info["type"] = width == 1 ? "SCALAR" : "VEC\(width)"
            accessors.append(info)
            return accessors.count - 1
        }

        mutating func add(_ s: Surface) {
            let pos = accessor(s.positions, width: 3,
                bounds: ["min": [s.low.x, s.low.y, s.low.z], "max": [s.high.x, s.high.y, s.high.z]])
            var attributes = ["POSITION": pos, "NORMAL": accessor(s.normals, width: 3)]
            var pbr: Object = ["metallicFactor": s.metallic, "roughnessFactor": s.roughness]
            let rgb = s.uv.isEmpty ? s.color : SIMD3<Float>(repeating: 1)
            pbr["baseColorFactor"] = [rgb.x, rgb.y, rgb.z, s.opacity]
            if !s.uv.isEmpty {
                attributes["TEXCOORD_0"] = accessor(s.uv, width: 2)
                pbr["baseColorTexture"] = ["index": 0]
            }
            let primitive: Object = ["attributes": attributes, "indices": accessor(s.indices, width: 1), "material": materials.count]
            materials.append(["pbrMetallicRoughness": pbr, "alphaMode": s.opacity < 1 ? "BLEND" : "OPAQUE"])
            nodes.append(["mesh": meshes.count, "name": s.name])
            meshes.append(["primitives": [primitive]])
        }

        mutating func encode(texture: Data?, title: String?) throws -> Data {
            var root: Object = ["asset": ["version": "2.0", "generator": "MacCad"], "scene": 0,
                "scenes": [["nodes": Array(nodes.indices)]], "nodes": nodes, "meshes": meshes,
                "materials": materials, "accessors": accessors]
            if let title { root["extras"] = ["title": title] }
            if let texture {
                let id = texture.withUnsafeBytes { buffer($0) }
                root["images"] = [["bufferView": id, "mimeType": "image/png"] as Object]
                root["samplers"] = [["wrapS": 33071, "wrapT": 33071, "minFilter": 9729]]
                root["textures"] = [["source": 0, "sampler": 0]]
            }
            root["bufferViews"] = views
            root["buffers"] = [["byteLength": binary.count]]
            var json = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
            while json.count % 4 != 0 { json.append(32) }
            var file = Data()
            func words(_ words: UInt32...) { words.withUnsafeBytes { file.append(contentsOf: $0) } }
            words(0x46546c67, 2, UInt32(28 + json.count + binary.count), UInt32(json.count), 0x4e4f534a)
            file.append(json)
            words(UInt32(binary.count), 0x004e4942)
            file.append(binary)
            try Task.checkCancellation()
            return file
        }
    }

    private static func append(_ s: Surface, index: Int, to data: inout Data) throws {
        let material = "/Assembly/Finish_\(index)"
        func put(_ text: String) { data.append(contentsOf: text.utf8) }
        func array(_ count: Int, vertex: Bool = false, _ element: (Int) -> String) throws {
            put("[")
            for i in 0..<count {
                if i % 4096 == 0 { try Task.checkCancellation() }
                if i > 0 { put(",") }
                put(element(i))
            }
            put(vertex ? "] (interpolation = \"vertex\")\n" : "]\n")
        }
        func triples(_ values: [Float], vertex: Bool = false) throws {
            try array(values.count / 3, vertex: vertex) { i in
                let k = i * 3
                return "(\(values[k]),\(values[k+1]),\(values[k+2]))"
            }
        }
        put("""
        def Material "Finish_\(index)" {
            token outputs:surface.connect = <\(material)/Shader.outputs:surface>
            def Shader "Shader" {
                uniform token info:id = "UsdPreviewSurface"
                float inputs:metallic = \(s.metallic)
                float inputs:roughness = \(s.roughness)
                float inputs:opacity = \(s.opacity)
                token outputs:surface

        """)
        if s.uv.isEmpty {
            put("color3f inputs:diffuseColor = (\(s.color.x),\(s.color.y),\(s.color.z))\n}\n")
        } else {
            put("""
                color3f inputs:diffuseColor.connect = <\(material)/Image.outputs:rgb>
            }
            def Shader "UV" {
                uniform token info:id = "UsdPrimvarReader_float2"
                string inputs:varname = "st"
                float2 outputs:result
            }
            def Shader "Image" {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @Decal.png@
                token inputs:sourceColorSpace = "sRGB"
                token inputs:wrapS = "clamp"
                token inputs:wrapT = "clamp"
                float2 inputs:st.connect = <\(material)/UV.outputs:result>
                float3 outputs:rgb
            }

            """)
        }
        put("""
        }
        def Mesh "Part_\(index)" (
            prepend apiSchemas = ["MaterialBindingAPI"]
        ) {
            rel material:binding = <\(material)>
            uniform token subdivisionScheme = "none"
            int[] faceVertexCounts =
        """)
        try array(s.indices.count / 3) { _ in "3" }
        put("int[] faceVertexIndices = ")
        try array(s.indices.count) { String(s.indices[$0]) }
        put("point3f[] points = ")
        try triples(s.positions)
        put("normal3f[] normals = ")
        try triples(s.normals, vertex: true)
        if !s.uv.isEmpty {
            put("texCoord2f[] primvars:st = ")
            try array(s.uv.count / 2, vertex: true) { "(\(s.uv[$0 * 2]),\(1 - s.uv[$0 * 2 + 1]))" }
        }
        put("}\n")
    }
}
