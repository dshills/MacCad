import Foundation
import ImageIO
import CoreGraphics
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
            let a = mesh.vertices[Int(mesh.indices[i * 3])]
            let b = mesh.vertices[Int(mesh.indices[i * 3 + 1])]
            let c = mesh.vertices[Int(mesh.indices[i * 3 + 2])]
            let weight = length(cross(b.position - a.position, c.position - a.position))
            normal += SIMD3<Double>(a.normal) * weight
            moment += (a.position + b.position + c.position) * (weight / 3)
            area += weight
        }
        guard area > 0, length(normal) > 0 else { return nil }
        let z = normalize(normal)
        let up = abs(z.z) > 0.9999 ? SIMD3<Double>(0, 1, 0) : SIMD3<Double>(0, 0, 1)
        let x = normalize(cross(up, z)), y = cross(z, x)
        let center = moment / area + x * decal.offsetX + y * decal.offsetY
        let angle = decal.angle * .pi / 180
        let scale = Double(decal.width - 2) / decal.widthMM
        func plane(_ axis: SIMD3<Double>, _ pixels: Int) -> SIMD4<Float> {
            let vector = axis * (scale / Double(pixels))
            return SIMD4(SIMD3<Float>(vector), Float(0.5 - dot(center, vector)))
        }
        face = ordinal
        u = plane(x * cos(angle) + y * sin(angle), decal.width)
        v = plane(x * sin(angle) - y * cos(angle), decal.height)
    }
}
