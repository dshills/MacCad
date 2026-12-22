import CoreGraphics
import Foundation
import ImageIO
import MacCadCore
import MacCadSketch
import simd

typealias StudioDecal = SavedCameraView.Studio.Decal

extension SavedCameraView.Studio.Decal {
    static func load(_ url: URL, body: CADID, reference: String, widthMM: Double) throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "png",
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, (1...10_000_000).contains(info.fileSize ?? 0),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = metadata[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(w),
              let h = metadata[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(h),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 510
              ] as CFDictionary) else {
            throw SketchError.invalid("Choose a PNG up to 4096 × 4096 and 10 MB.")
        }
        let width = image.width + 2, height = image.height + 2
        var pixels = Data(count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                      bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
                throw SketchError.invalid("Cannot read the decal colors.")
            }
            context.draw(image, in: CGRect(x: 1, y: 1, width: image.width, height: image.height))
        }
        return try Self(body: body, reference: reference, width: width, height: height, pixels: pixels, widthMM: widthMM)
    }
}

/// MOD-74/77. Draw the actual cam trace on the paper, before Studio lighting,
/// depth testing and lens effects. Never attach this temporary print to a saved view.
extension SavedCameraView.Studio.Decal {
    static func writingInk(_ bank: WritingBank, through degrees: Double, on bodies: [EvaluatedBody]) -> Self? {
        guard degrees.isFinite, degrees != 0, let paper = bodies.first(where: { body in
            // Match the sheet by its physical registration, even if renamed.
            let box = body.scene.properties
            return simd_distance(box.minimum, [-53, -135, 15]) < 0.001
                && simd_distance(box.maximum, [53, -69, WritingBank.paperZ]) < 0.001
        }) else { return nil }
        let mesh = paper.scene.mesh
        guard let top = mesh.faceKeys.indices.first(where: { i in
            mesh.vertices[Int(mesh.indices[i * 3])].normal.z > 0.9999 && mesh.planarFaceKeys.contains(mesh.faceKeys[i])
        }), let reference = mesh.faceReferences[mesh.faceKeys[top]] else { return nil }
        let strokes = WritingMachine.ink(bank, through: min(360, max(-360, degrees)))
        guard !strokes.isEmpty else { return nil }

        // The decal sampler uses top-left rows with a transparent one-pixel gutter.
        let width = 512, height = 322, widthMM = 106.0
        let scale = Double(width - 2) / widthMM
        var pixels = Data(count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.translateBy(x: Double(width) / 2, y: Double(height) / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -WritingBank.restTip.x, y: -WritingBank.restTip.y)
            context.setStrokeColor(red: 0.035, green: 0.085, blue: 0.20, alpha: 1)
            context.setLineWidth(0.9)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for path in strokes {
                context.addLines(between: path.map { CGPoint(x: $0.x, y: $0.y) })
            }
            context.strokePath()
            return true
        }
        guard drawn, var result = try? Self(body: paper.id, reference: reference, width: width, height: height,
                                           pixels: pixels, widthMM: widthMM) else { return nil }
        result.finish = .matte
        return result
    }
}

/// Same face clipping, physical size and top-left texture coordinates for Metal and both review formats.
struct StudioDecalPlacement {
    let face: UInt32
    let u, v: SIMD4<Float>

    init?(_ decal: StudioDecal, mesh: DisplayMesh) {
        guard (try? decal.validate()) != nil,
              let ordinal = mesh.faceOrdinal(for: mesh.preferredFaceReference(decal.reference)),
              mesh.planarFaceKeys.contains(ordinal) else { return nil }
        var moment = SIMD3<Double>.zero, normal = SIMD3<Double>.zero, area = 0.0
        for (i, key) in mesh.faceKeys.enumerated() where key == ordinal {
            let a = mesh.vertices[Int(mesh.indices[i * 3])], b = mesh.vertices[Int(mesh.indices[i * 3 + 1])]
            let c = mesh.vertices[Int(mesh.indices[i * 3 + 2])]
            let weight = length(cross(b.position - a.position, c.position - a.position))
            normal += SIMD3<Double>(a.normal) * weight
            moment += (a.position + b.position + c.position) * (weight / 3)
            area += weight
        }
        guard area > 0, length(normal) > 0 else { return nil }
        let z = normalize(normal)
        let x = normalize(cross(abs(z.z) > 0.9999 ? SIMD3<Double>(0, 1, 0) : SIMD3<Double>(0, 0, 1), z)), y = cross(z, x)
        let center = moment / area + x * decal.offsetX + y * decal.offsetY
        let angle = decal.angle * .pi / 180, scale = Double(decal.width - 2) / decal.widthMM
        func plane(_ axis: SIMD3<Double>, _ pixels: Int) -> SIMD4<Float> {
            let vector = axis * (scale / Double(pixels))
            return SIMD4(SIMD3<Float>(vector), Float(0.5 - dot(center, vector)))
        }
        face = ordinal
        u = plane(x * cos(angle) + y * sin(angle), decal.width)
        v = plane(x * sin(angle) - y * cos(angle), decal.height)
    }
}
