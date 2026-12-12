import CoreGraphics
import Foundation
import ImageIO
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers
import simd

enum PartLibraryThumbnail {
    private static let size = 192

    static func render(_ bodies: [EvaluatedBody], presets: [CADID: BodyAppearancePreset]) async throws -> Data? {
        let work = Task.detached(priority: .utility) {
            try rasterize(bodies.map { ($0.scene.mesh, color($0, preset: presets[$0.id] ?? .default)) })
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private static func rasterize(_ inputs: [(mesh: DisplayMesh, color: SIMD3<Double>)]) throws -> Data? {
        let triangles = inputs.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        let vertices = inputs.reduce(0) { $0 + $1.mesh.vertices.count }
        guard let origin = inputs.first?.mesh.origin, (1...50_000).contains(triangles),
              (3...400_000).contains(vertices) else { return nil }

        let eye = simd_normalize(SIMD3<Double>(1, -1, 0.8))
        let right = simd_normalize(simd_cross(SIMD3(0, 0, 1), eye))
        let up = simd_cross(eye, right)
        let light = simd_normalize(eye * 0.8 - right * 0.55 + up * 0.85)
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        var projections: [[SIMD3<Double>]] = []
        for (mesh, _) in inputs {
            try Task.checkCancellation()
            let translation = mesh.origin - origin
            var projected = [SIMD3<Double>](repeating: .zero, count: mesh.vertices.count)
            for key in Set(mesh.indices) {
                let i = Int(key), p = mesh.vertices[i].position + translation
                let x = simd_dot(p, right), y = -simd_dot(p, up)
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                projected[i] = SIMD3(x, y, simd_dot(p, eye))
            }
            projections.append(projected)
        }
        let span = max(maxX - minX, maxY - minY)
        guard span.isFinite, span > 0 else { return nil }
        let scale = Double(size - 26) / span
        let offset = SIMD2((minX + maxX) / 2, (minY + maxY) / 2)
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        var depth = [Double](repeating: -.infinity, count: size * size)
        var remainingSamples = 8_000_000
        for (input, projected) in zip(inputs, projections) {
            let screen = projected.map { point in
                SIMD3((point.x - offset.x) * scale + Double(size) / 2,
                      (point.y - offset.y) * scale + Double(size) / 2, point.z)
            }
            guard try shade(input.mesh, color: input.color, projected: screen, light: light,
                            pixels: &pixels, depth: &depth, remainingSamples: &remainingSamples) else { return nil }
        }
        return encode(pixels)
    }

    private static func shade(_ mesh: DisplayMesh, color: SIMD3<Double>, projected: [SIMD3<Double>], light: SIMD3<Double>,
                              pixels: inout [UInt8], depth: inout [Double], remainingSamples: inout Int) throws -> Bool {
        for index in stride(from: 0, to: mesh.indices.count, by: 3) {
            if index.isMultiple(of: 1536) { try Task.checkCancellation() }
            let ai = Int(mesh.indices[index]), bi = Int(mesh.indices[index + 1]), ci = Int(mesh.indices[index + 2])
            let a = projected[ai], b = projected[bi], c = projected[ci]
            let ab = b - a, ac = c - a
            let area = ab.x * ac.y - ab.y * ac.x
            guard abs(area) > 1e-10 else { continue }
            let x0 = max(0, Int(floor(min(a.x, b.x, c.x)))), x1 = min(size - 1, Int(ceil(max(a.x, b.x, c.x))))
            let y0 = max(0, Int(floor(min(a.y, b.y, c.y)))), y1 = min(size - 1, Int(ceil(max(a.y, b.y, c.y))))
            guard x0 <= x1, y0 <= y1 else { continue }
            remainingSamples -= (x1 - x0 + 1) * (y1 - y0 + 1)
            guard remainingSamples >= 0 else { return false }
            let normals = [ai, bi, ci].map { SIMD3<Double>(mesh.vertices[$0].normal) }
            let diffuse = normals.map { simd_dot($0, light) }
            for y in y0...y1 {
                for x in x0...x1 {
                    let dx = Double(x) + 0.5 - a.x, dy = Double(y) + 0.5 - a.y
                    let u = (dx * ac.y - dy * ac.x) / area
                    let v = (ab.x * dy - ab.y * dx) / area
                    guard u >= -1e-8, v >= -1e-8, u + v <= 1 + 1e-8 else { continue }
                    let z = a.z + u * ab.z + v * ac.z
                    let pixel = y * size + x
                    guard z > depth[pixel] else { continue }
                    depth[pixel] = z
                    let shading = 0.49 + 0.51 * max(0, diffuse[0] * (1 - u - v) + diffuse[1] * u + diffuse[2] * v)
                    for channel in 0..<3 { pixels[pixel * 4 + channel] = UInt8(min(255, 255 * color[channel] * shading)) }
                    pixels[pixel * 4 + 3] = 255
                }
            }
        }
        return true
    }

    private static func encode(_ pixels: [UInt8]) -> Data? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: size * 4, space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func color(_ body: EvaluatedBody, preset: BodyAppearancePreset) -> SIMD3<Double> {
        switch preset {
        case .plastic: SIMD3(0.32, 0.61, 0.94)
        case .steel: SIMD3(0.55, 0.65, 0.76)
        case .aluminum: SIMD3(0.85, 0.89, 0.92)
        case .default:
            if let color = body.rgba, color.count >= 3 {
                SIMD3(color[0], color[1], color[2]).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1))
            } else { SIMD3(0.51, 0.73, 0.96) }
        }
    }
}
