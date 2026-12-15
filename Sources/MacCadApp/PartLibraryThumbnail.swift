import CoreGraphics
import Foundation
import ImageIO
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers
import simd

enum PartLibraryThumbnail {
    private static let size = 192
    private typealias Input = (mesh: DisplayMesh, color: SIMD3<Double>)
    private typealias Projection = (input: Input, points: [SIMD3<Double>])

    private struct Frame {
        let scale: Double
        let offset: SIMD2<Double>
    }

    private struct Projector {
        let origin: SIMD3<Double>
        let eye: SIMD3<Double>
        let right: SIMD3<Double>
        let up: SIMD3<Double>
        private var minimum = SIMD2<Double>(repeating: .infinity)
        private var maximum = SIMD2<Double>(repeating: -.infinity)

        init(origin: SIMD3<Double>, pitch: Double) {
            self.origin = origin
            eye = simd_normalize(SIMD3(1, -1, pitch))
            right = simd_normalize(simd_cross(SIMD3(0, 0, 1), eye))
            up = simd_cross(eye, right)
        }

        var light: SIMD3<Double> { simd_normalize(eye * 0.8 - right * 0.55 + up * 0.85) }

        var frame: Frame? {
            let extent = maximum - minimum
            let span = max(extent.x, extent.y)
            guard span.isFinite, span > 0 else { return nil }
            return Frame(scale: Double(size - 26) / span, offset: (minimum + maximum) / 2)
        }

        mutating func project(_ inputs: [Input]) throws -> [Projection]? {
            var projections: [Projection] = []
            for input in inputs {
                try Task.checkCancellation()
                let mesh = input.mesh, translation = mesh.origin - origin
                var points = [SIMD3<Double>](repeating: .zero, count: mesh.vertices.count)
                for (index, key) in Set(mesh.indices).enumerated() {
                    if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                    let vertex = Int(key), point = mesh.vertices[vertex].position + translation
                    let projected = SIMD2(simd_dot(point, right), -simd_dot(point, up)), depth = simd_dot(point, eye)
                    guard projected.x.isFinite, projected.y.isFinite, depth.isFinite else { return nil }
                    minimum = simd_min(minimum, projected); maximum = simd_max(maximum, projected)
                    points[vertex] = SIMD3(projected.x, projected.y, depth)
                }
                projections.append((input, points))
            }
            return projections
        }
    }

    private struct StoryImageFailure: LocalizedError {
        var errorDescription: String? { "This history frame could not be rendered within the preview limits." }
    }

    static func render(_ bodies: [EvaluatedBody], presets: [CADID: BodyAppearancePreset]) async throws -> Data? {
        let work = Task.detached(priority: .utility) {
            try rasterize(bodies.map { ($0.scene.mesh, color($0, preset: presets[$0.id] ?? .default)) })
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    static func renderStory(before: [DisplayMesh], after: [(mesh: DisplayMesh, affected: Bool)]) async throws -> (before: Data?, after: Data?) {
        let work = Task.detached(priority: .utility) { () throws -> (Data?, Data?) in
            try Task.checkCancellation()
            guard let origin = before.first?.origin ?? after.first?.mesh.origin else { return (nil, nil) }
            let neutral = SIMD3<Double>(0.69, 0.73, 0.77), cyan = SIMD3<Double>(0.28, 0.85, 0.94)
            var projector = Projector(origin: origin, pitch: 1)
            guard let left = try projector.project(before.map { ($0, neutral) }),
                  let right = try projector.project(after.map { ($0.mesh, $0.affected ? cyan : neutral) }),
                  let frame = projector.frame else { throw StoryImageFailure() }
            let light = projector.light
            func draw(_ projections: [Projection]) throws -> Data? {
                guard !projections.isEmpty else { return nil }
                guard let png = try rasterize(projections, in: frame, light: light), png.count <= 100_000 else {
                    throw StoryImageFailure()
                }
                return png
            }
            return (try draw(left), try draw(right))
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private static func rasterize(_ inputs: [Input]) throws -> Data? {
        let triangles = inputs.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        let vertices = inputs.reduce(0) { $0 + $1.mesh.vertices.count }
        guard let origin = inputs.first?.mesh.origin, (1...50_000).contains(triangles),
              (3...400_000).contains(vertices) else { return nil }
        var projector = Projector(origin: origin, pitch: 0.8)
        guard let projections = try projector.project(inputs), let frame = projector.frame else { return nil }
        return try rasterize(projections, in: frame, light: projector.light)
    }

    private static func rasterize(_ projections: [Projection], in frame: Frame, light: SIMD3<Double>) throws -> Data? {
        try Task.checkCancellation()
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        var depth = [Double](repeating: -.infinity, count: size * size)
        var remainingSamples = 8_000_000
        for (input, projected) in projections {
            let screen = projected.map { point in
                SIMD3((point.x - frame.offset.x) * frame.scale + Double(size) / 2,
                      (point.y - frame.offset.y) * frame.scale + Double(size) / 2, point.z)
            }
            guard try shade(input.mesh, color: input.color, projected: screen, light: light,
                            pixels: &pixels, depth: &depth, remainingSamples: &remainingSamples) else { return nil }
        }
        try Task.checkCancellation()
        return encode(pixels)
    }

    static func shade(_ mesh: DisplayMesh, color: SIMD3<Double>, projected: [SIMD3<Double>], light: SIMD3<Double>,
                              pixels: inout [UInt8], depth: inout [Double], remainingSamples: inout Int, size: Int = PartLibraryThumbnail.size,
                              stress: ShaftStress? = nil) throws -> Bool {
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
            let stations = stress.map { map in
                [ai, bi, ci].map { simd_dot(mesh.worldPoint(mesh.vertices[$0].position) - map.frame.origin, map.frame.xDirection) }
            }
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
                    var tint = color
                    if let stress, let stations {
                        let station = stations[0] * (1-u-v) + stations[1] * u + stations[2] * v
                        tint = stress.color(at: station)
                    }
                    for channel in 0..<3 { pixels[pixel * 4 + channel] = UInt8(min(255, 255 * tint[channel] * shading)) }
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
        default:
            SIMD3<Double>(preset.surface?.color ?? SIMD3(repeating: 0.5))
        }
    }
}
