import Foundation
import MacCadSketch
import simd

/// MOD-135. Store the processed observation, not a path or a bookmark. Binary
/// triples keep point clouds within the same manifest budget as photographs.
public struct ScanObservation: Sendable, Equatable, Codable {
    public typealias Point = SIMD3<Double>
    public let name: String
    public let points: [Point]
    public let triangles: [SIMD3<Int>]
    public let minimum, maximum: Point
    private enum CodingKeys: String, CodingKey { case name, xyz64LE, triangles32LE }
    private static let invalid = SketchError.invalid("Check the scan coordinates and triangle references.")

    public init(name: String, points: [Point], triangles: [SIMD3<Int>]) throws {
        guard !name.isEmpty, name.utf8.count <= 512, (1...300_000).contains(points.count),
              triangles.count <= 500_000 else { throw Self.invalid }
        var low = points[0], high = low
        for p in points {
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite, simd_reduce_max(abs(p)) <= 1e7 else { throw Self.invalid }
            low = simd_min(low,p); high = simd_max(high,p)
        }
        for t in triangles {
            guard t.x != t.y, t.y != t.z, t.x != t.z,
                  (0..<3).allSatisfy({ points.indices.contains(t[$0]) }) else { throw Self.invalid }
        }
        self.name = name; self.points = points; self.triangles = triangles
        minimum = low; maximum = high
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        var xyz = Data(capacity: points.count*24), faces = Data(capacity: triangles.count*12)
        for p in points {
            for i in 0..<3 { withUnsafeBytes(of: p[i].bitPattern.littleEndian) { xyz.append(contentsOf: $0) } }
        }
        for f in triangles {
            for i in 0..<3 { withUnsafeBytes(of: UInt32(f[i]).littleEndian) { faces.append(contentsOf: $0) } }
        }
        try c.encode(xyz, forKey: .xyz64LE)
        try c.encode(faces, forKey: .triangles32LE)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let xyz = try c.decode(Data.self, forKey: .xyz64LE), faces = try c.decode(Data.self, forKey: .triangles32LE)
        guard xyz.count <= 300_000*24, xyz.count % 24 == 0, faces.count <= 500_000*12,
              faces.count % 12 == 0 else { throw Self.invalid }
        let points = xyz.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            func read(_ i: Int) -> Double { Double(bitPattern: UInt64(littleEndian: b.loadUnaligned(fromByteOffset:i, as:UInt64.self))) }
            return stride(from:0,to:b.count,by:24).map { Point(read($0),read($0+8),read($0+16)) }
        }
        let triangles = faces.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            func read(_ i: Int) -> Int { Int(UInt32(littleEndian:b.loadUnaligned(fromByteOffset:i, as:UInt32.self))) }
            return stride(from:0,to:b.count,by:12).map { SIMD3<Int>(read($0),read($0+4),read($0+8)) }
        }
        try self.init(name:c.decode(String.self,forKey:.name),points:points,triangles:triangles)
    }
}

/// MOD-137 and MOD-140. Links follow parameter identity across a rename. Removed
/// sources stay unresolved until explicitly detached or relinked.
public struct ScanStudy: Codable, Sendable, Equatable {
    public struct Link: Codable, Sendable, Equatable {
        public let parameterID: CADID
        public let measurementID: CADID?
        public let axis: Int?
        public let offsetMM: Double

        public init(parameterID: CADID, measurementID: CADID?, axis: Int?, offsetMM: Double) {
            self.parameterID = parameterID; self.measurementID = measurementID
            self.axis = axis; self.offsetMM = offsetMM
        }
    }

    public struct Trial: Codable, Sendable, Equatable {
        public let targetMM, measuredMM: Double
        public var correctionMM: Double { targetMM - measuredMM }
        public init(targetMM: Double, measuredMM: Double) {
            self.targetMM = targetMM; self.measuredMM = measuredMM
        }
    }

    /// MOD-169. Capture positions are estimates until a known span is supplied.
    public struct Capture: Codable, Sendable, Equatable {
        public let photos, skipped, originalCount: Int
        public var calibratedMM: Double?
        public init(photos: Int, skipped: Int, originalCount: Int) {
            self.photos = photos; self.skipped = skipped; self.originalCount = originalCount
        }
    }
    /// The requested opening is the actual CAD size printed on that trial,
    /// including any prior compensation. This prevents accumulating corrections.
    public struct Coupon: Codable, Sendable, Equatable {
        public let profile: String
        public let designedMM, actualMM: SIMD2<Double>
        public init(profile: String, designedMM: SIMD2<Double>, actualMM: SIMD2<Double>) {
            self.profile = profile; self.designedMM = designedMM; self.actualMM = actualMM
        }
    }
    public var capture: Capture?
    public var coupons: [Coupon]?
    public var needsScale: Bool { capture != nil && capture?.calibratedMM == nil }
    public var scan: ScanObservation?
    public var links: [Link] = []
    public var trials: [Trial] = []
    public init() {}
    public func validate() throws {
        if let capture {
            guard scan != nil, (6...200).contains(capture.photos), (0...capture.photos).contains(capture.skipped),
                  capture.originalCount >= 12, capture.calibratedMM.map({ (0.001...1e7).contains($0) }) ?? true
            else { throw SketchError.invalid("Check the photo count and calibration length.") }
        }
        if let coupons {
            guard coupons.count <= 128, coupons.allSatisfy({ coupon in
                !coupon.profile.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
                coupon.profile.utf8.count <= 120 && [coupon.designedMM,coupon.actualMM].allSatisfy {
                    (0.05...10000).contains($0.x) && (0.05...10000).contains($0.y)
                }
            }) else { throw SketchError.invalid("Use a named process, positive opening dimensions and at most 128 coupons.") }
        }
        guard links.count <= 128, trials.count <= 128, Set(links.map(\.parameterID)).count == links.count,
              links.allSatisfy({ ($0.axis == nil) != ($0.measurementID == nil) &&
                  ($0.axis.map { (0...2).contains($0) } ?? true) && abs($0.offsetMM) <= 1e7 }),
              trials.allSatisfy({ $0.targetMM > 0 && $0.measuredMM > 0 && $0.targetMM <= 1e7 && $0.measuredMM <= 1e7 })
        else { throw SketchError.invalid("Use up to 128 unique links and 128 positive fit measurements.") }
    }

    public func reading(_ link: Link, in manifest: PartManifest) throws -> Double {
        if let axis = link.axis, (0...2).contains(axis), let scan {
            guard !needsScale else { throw SketchError.invalid("Calibrate the photo cloud before using its dimensions.") }
            return scan.maximum[axis] - scan.minimum[axis] + link.offsetMM
        }
        if let id = link.measurementID,
           let reading = try PhotoMeasurement.resolve(manifest.photoMeasurements, references:manifest.photoReferences)
            .first(where: { $0.id == id }) { return reading.valueMM + link.offsetMM }
        throw SketchError.invalid("This measurement is missing. Restore it or remove the link.")
    }
}
