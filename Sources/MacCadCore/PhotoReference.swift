import Foundation
import MacCadSketch
import simd

/// Photograph axes follow the existing sketch axes. The depth is the omitted
/// world coordinate, including +Y for XZ, whose sketch normal points toward −Y.
public typealias PhotoPlane = DatumPlane
public extension DatumPlane {
    func local(_ world: SIMD3<Double>) -> Point2 {
        Point2(self == .yz ? world.y : world.x, self == .xy ? world.y : world.z)
    }
    func depth(_ world: SIMD3<Double>) -> Double {
        switch self { case .xy: world.z; case .xz: world.y; case .yz: world.x }
    }
    func world(_ local: Point2, depth: Double) -> SIMD3<Double> {
        switch self {
        case .xy: [local.x, local.y, depth]
        case .xz: [local.x, depth, local.y]
        case .yz: [depth, local.x, local.y]
        }
    }
}

/// MOD-129. Pixel coordinates use the oriented, stored image. (0,0) is its
/// top left boundary. Origin is the shared world position of the first pin.
public struct PhotoCalibration: Equatable, Codable, Sendable {
    public var points: [Point2]
    public var widthMM: Double
    public var heightMM: Double?
    public var origin: SIMD3<Double>

    public init(points: [Point2], widthMM: Double, heightMM: Double? = nil, origin: SIMD3<Double> = .zero) {
        self.points = points; self.widthMM = widthMM; self.heightMM = heightMM; self.origin = origin
    }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["points","widthMM","heightMM","origin"])
        try self.init(points: o.get("points"), widthMM: o.get("widthMM"), heightMM: o.getPresent("heightMM"),
                      origin: o.get("origin"))
    }
}

public struct PhotoReference: Equatable, Codable, Identifiable, Sendable {
    public static let maximumCount = 12
    public let id: CADID
    public var name: String
    public var image: PhotoImage
    public var plane: PhotoPlane
    public var calibration: PhotoCalibration
    public var opacity: Double
    public var visible: Bool

    public init(id: CADID = CADID(), name: String, image: PhotoImage, plane: PhotoPlane = .xy,
                calibration: PhotoCalibration, opacity: Double = 0.55, visible: Bool = true) {
        self.id = id; self.name = name; self.image = image; self.plane = plane
        self.calibration = calibration; self.opacity = opacity; self.visible = visible
    }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["id","name","image","plane","calibration","opacity","visible"])
        try self.init(id: o.get("id"), name: o.get("name"), image: o.get("image"), plane: o.get("plane"),
                      calibration: o.get("calibration"), opacity: o.get("opacity"), visible: o.get("visible"))
    }

    public var frame: SketchFrame {
        let axes = SketchFrame(plane)
        return .init(origin: plane.world(.zero, depth: plane.depth(calibration.origin)),
                     xDirection: axes.xDirection, yDirection: axes.yDirection)
    }

    public func mapping() throws -> PhotoMapping { try PhotoMapping(self) }

    /// Reposition a calibrated image without changing its scale or perspective.
    public mutating func align(pixel: Point2, to world: SIMD3<Double>) throws {
        guard image.contains(pixel) else { throw SketchError.invalid("Place the alignment pin on the photograph.") }
        let current = try mapping().checkedWorld(pixel)
        var candidate = self
        candidate.calibration.origin += world - current
        _ = try candidate.mapping()
        self = candidate
    }

    static func validate(_ references: [Self], measurements: [PhotoMeasurement]) throws {
        guard !references.isEmpty || !measurements.isEmpty else { return }
        guard references.count <= maximumCount,
              references.reduce(0, { $0 + $1.image.data.count }) <= 16 * 1024 * 1024 else {
            throw SketchError.invalid("Store up to 12 reference images totaling 16 MiB. Crop or downsize a photo.")
        }
        for reference in references {
            guard !reference.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  reference.name.utf8.count <= 256, (0...1).contains(reference.opacity) else {
                throw SketchError.invalid("Give each reference a name up to 256 UTF-8 bytes and opacity from 0 to 1.")
            }
            _ = try reference.mapping()
        }
        _ = try PhotoMeasurement.resolve(measurements, references: references)
    }
}

public struct PhotoMapping: Sendable {
    private let mmToPixels, pixelsToMM: simd_double3x3
    public let frame: SketchFrame

    fileprivate init(_ ref: PhotoReference) throws {
        let c = ref.calibration, p = c.points, limit = SketchCoordinateSpace.worldLimit
        let sizeRange = 0.001...limit
        guard sizeRange.contains(c.widthMM), simd_reduce_max(abs(c.origin)) <= limit,
              c.origin.x.isFinite, c.origin.y.isFinite, c.origin.z.isFinite,
              p.allSatisfy(ref.image.contains) else {
            throw SketchError.invalid("Choose pins on the image, a positive length and a datum within the workspace.")
        }
        let anchor = ref.plane.local(c.origin)
        let unitToPixels: simd_double3x3
        let height: Double
        switch (p.count, c.heightMM) {
        case (2, nil):
            let axis = p[1] - p[0]
            guard simd_length(axis) >= 1 else { throw SketchError.invalid("Separate the two scale pins by at least one pixel.") }
            unitToPixels = simd_double3x3(SIMD3(axis, 0), [-axis.y, axis.x, 0], SIMD3(p[0], 1))
            height = c.widthMM
        case (4, let h?):
            guard sizeRange.contains(h) else { throw SketchError.invalid("Enter a positive reference height in millimeters.") }
            height = h
            unitToPixels = try Self.squareToPhoto(p)
        default:
            throw SketchError.invalid("Use two scale pins and a length, or four corners with width and height.")
        }
        // Convert sketch coordinates to a unit square with V pointing down.
        let normalize = simd_double3x3([1/c.widthMM,0,0], [0,-1/height,0], [-anchor.x/c.widthMM,anchor.y/height,1])
        mmToPixels = unitToPixels * normalize
        pixelsToMM = mmToPixels.inverse
        frame = ref.frame
        for pixel in p {
            let mm = millimeters(pixel)
            guard abs(mm.x) <= limit, abs(mm.y) <= limit else {
                throw SketchError.invalid("The calibrated pins fall outside the modeling workspace.")
            }
        }
    }

    private static func squareToPhoto(_ p: [Point2]) throws -> simd_double3x3 {
        func cross(_ a: Point2, _ b: Point2) -> Double { a.x*b.y - a.y*b.x }
        for i in 0..<4 {
            let u = p[(i+1)%4] - p[i], v = p[(i+2)%4] - p[(i+1)%4]
            guard simd_length(u) >= 1, cross(u, v) >= max(1, 1e-5 * simd_length(u) * simd_length(v)) else {
                throw SketchError.invalid("Pick four separated corners clockwise, from top left to bottom left.")
            }
        }
        // Solve the perspective terms before the affine columns. Convexity
        // above keeps the denominator away from zero even for a rotated plate.
        let a = p[1] - p[2], b = p[3] - p[2], delta = (p[0] - p[1]) + (p[2] - p[3])
        let d = cross(a,b), g = cross(delta,b)/d, h = cross(a,delta)/d
        return simd_double3x3(SIMD3(p[1]*(1+g) - p[0], g), SIMD3(p[3]*(1+h) - p[0], h), SIMD3(p[0],1))
    }

    /// A pixel on or behind a projective horizon has no finite location on the plate.
    private func transform(_ point: Point2, by matrix: simd_double3x3) -> Point2 {
        let value = matrix * SIMD3(point,1)
        guard value.z > 1e-10 else { return .init(repeating: .nan) }
        return Point2(value.x,value.y)/value.z
    }
    public func millimeters(_ pixel: Point2) -> Point2 { transform(pixel, by: pixelsToMM) }
    /// Explicit user picks must have physical coordinates. Raster tracing instead
    /// discards whole outlines crossing the horizon using the unchecked transform.
    public func checkedWorld(_ pixel: Point2) throws -> SIMD3<Double> {
        let p = millimeters(pixel)
        guard abs(p.x) <= SketchCoordinateSpace.worldLimit, abs(p.y) <= SketchCoordinateSpace.worldLimit else {
            throw SketchError.invalid("Pick a point inside the modeling workspace on the calibrated side of the perspective horizon.")
        }
        return frame.world(p)
    }

    public func pixel(_ millimeters: Point2) -> Point2 { transform(millimeters, by: mmToPixels) }
    public func world(_ pixel: Point2) -> SIMD3<Double> { frame.world(millimeters(pixel)) }
}
