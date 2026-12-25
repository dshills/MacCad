import CoreGraphics
import Foundation
import ImageIO
import MacCadSketch

/// MOD-129. The manifest owns an oriented image, independent of the original
/// file. Pins always use the dimensions here, including after downsampling.
public struct PhotoImage: Codable, Equatable, Sendable {
    public let width, height: Int
    public let data: Data
    public static let maximumSide = 4096
    public static let maximumBytes = 5 * 1024 * 1024
    private static let importLimit = 40 * 1024 * 1024
    private static let invalid = SketchError.invalid("Choose a readable PNG, JPEG or HEIC photograph up to 40 MiB and 64 megapixels.")

    public init(contentsOf url: URL) throws {
        guard url.isFileURL, let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, (1...Self.importLimit).contains(info.fileSize ?? 0) else {
            throw Self.invalid
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try self.init(data: file.read(upToCount: Self.importLimit + 1) ?? Data())
    }

    private static func source(_ bytes: Data, importing: Bool) throws -> (CGImageSource, Int, Int) {
        guard !bytes.isEmpty, bytes.count <= (importing ? importLimit : maximumBytes),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              hasCompleteContainer(bytes, type: type, importing: importing),
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (2...32768).contains(w), (2...32768).contains(h), w*h <= 64_000_000,
              importing || (max(w,h) <= maximumSide && (info[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        else { throw invalid }
        return (source,w,h)
    }

    // ImageIO can mark a truncated PNG or JPEG as complete and silently
    // substitute blank pixels. Don't let a partial transfer become a template.
    private static func hasCompleteContainer(_ bytes: Data, type: String, importing: Bool) -> Bool {
        switch type {
        case "public.png": bytes.suffix(12).elementsEqual([0,0,0,0,73,69,78,68,174,66,96,130]) // IEND
        case "public.jpeg": hasJPEGEnd(bytes)
        case "public.heic", "public.heif": importing
        default: false
        }
    }

    // Phones append metadata or a motion clip after EOI. Skip whole segments,
    // since an embedded EXIF thumbnail has its own end marker.
    private static func hasJPEGEnd(_ bytes: Data) -> Bool {
        if bytes.suffix(2).elementsEqual([0xff,0xd9]) { return true }
        return bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            var i = 2
            while i + 1 < raw.count {
                guard raw[i] == 0xff else { i += 1; continue }
                switch raw[i + 1] {
                case 0xd9: return true
                case 0xff: i += 1
                case 0x00, 0x01, 0xd0...0xd8: i += 2
                default:
                    guard i + 3 < raw.count else { return false }
                    i += 2 + max(2, Int(raw[i + 2]) << 8 | Int(raw[i + 3]))
                }
            }
            return false
        }
    }

    public init(data: Data) throws {
        let (source,_,_) = try Self.source(data, importing: true)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maximumSide
        ]
        guard let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              (2...Self.maximumSide).contains(oriented.width), (2...Self.maximumSide).contains(oriented.height),
              let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: oriented.width, height: oriented.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Self.invalid }
        // Redraw onto paper to discard location metadata and make transparent
        // backgrounds identical for the tracer, the UI and exported templates.
        width = oriented.width; height = oriented.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.draw(oriented, in: bounds)
        guard let image = context.makeImage() else { throw Self.invalid }
        if CGImageSourceGetType(source) as String? == "public.png", let png = Self.encode(image, quality: nil) {
            self.data = png
        } else if let jpeg = Self.encode(image, quality: 0.94) ?? Self.encode(image, quality: 0.74) {
            self.data = jpeg
        } else {
            throw SketchError.invalid("The reference exceeds 5 MiB after compression. Crop the photo and import it again.")
        }
    }

    private static func encode(_ image: CGImage, quality: Double?) -> Data? {
        let bytes = NSMutableData()
        let type = quality == nil ? "public.png" : "public.jpeg"
        guard let dest = CGImageDestinationCreateWithData(bytes, type as CFString, 1, nil) else { return nil }
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest), bytes.length <= maximumBytes else { return nil }
        return bytes as Data
    }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["width","height","data"])
        width = try o.get("width"); height = try o.get("height"); data = try o.get("data")
        _ = try cgImage()
    }

    public func cgImage() throws -> CGImage {
        let (source,w,h) = try Self.source(data, importing: false)
        guard width == w, height == h,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              image.width == width, image.height == height,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw SketchError.invalid("The stored image is incomplete or its dimensions disagree with the reference.")
        }
        return image
    }

    public func contains(_ point: Point2) -> Bool {
        (0...Double(width)).contains(point.x) && (0...Double(height)).contains(point.y)
    }
}
