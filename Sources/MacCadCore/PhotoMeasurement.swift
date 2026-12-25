import Foundation
import MacCadSketch
import simd

/// MOD-131. Two orthogonal plane views determine all three coordinates.
/// Solve the equal-weight least squares problem independently per world axis.
/// Residuals test the repeated axes only. They say nothing about hidden detail.
public struct PhotoLandmark: Equatable, Sendable, Encodable {
    public let point: SIMD3<Double>
    public let maxErrorMM, rmsMM, spreadMM: Double
    public let residualsMM: [Double]

    public static func validate(_ stations: [Self], maximumErrorMM: Double) throws {
        guard maximumErrorMM.isFinite, maximumErrorMM >= 0 else {
            throw SketchError.invalid("Use a nonnegative landmark tolerance.")
        }
        guard stations.allSatisfy({ $0.maxErrorMM <= maximumErrorMM }) else {
            throw SketchError.invalid("The registered views disagree. Inspect each landmark before creating the wire.")
        }
    }

    public static func fit(_ samples: [(reference: PhotoReference, pixel: Point2)]) throws -> Self {
        guard (2...PhotoReference.maximumCount).contains(samples.count),
              Set(samples.map { $0.reference.id }).count == samples.count,
              Set(samples.map { $0.reference.plane }).count > 1 else {
            throw SketchError.invalid("Mark the same landmark once per image on at least two different planes.")
        }
        var sums = SIMD3<Double>.zero, counts = sums
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        let positions = try samples.map { ref, pixel in
            let frame = SketchFrame(ref.plane), observed = frame.xDirection + frame.yDirection
            guard ref.image.contains(pixel) else {
                throw SketchError.invalid("The landmark must be on the image and project inside the workspace.")
            }
            let planar = try ref.plane.local(ref.mapping().checkedWorld(pixel))
            let world = ref.plane.world(planar, depth: 0)
            sums += world; counts += observed
            for i in 0..<3 where observed[i] > 0 {
                low[i] = min(low[i], world[i]); high[i] = max(high[i], world[i])
            }
            return planar
        }
        let point = sums/counts
        let errors = zip(samples,positions).map { simd_distance($0.reference.plane.local(point),$1) }
        let meanSquared = errors.reduce(0.0) { $0 + $1*$1 } / Double(errors.count)
        return Self(point: point, maxErrorMM: errors.max() ?? 0, rmsMM: sqrt(meanSquared),
                    spreadMM: simd_reduce_max(high-low), residualsMM: errors)
    }
}

/// MOD-132. Store pixel picks instead of derived lengths, so changing the
/// scale cannot leave stale photo values alongside fixed measured dimensions.
public struct PhotoMeasurement: Identifiable, Sendable, Codable, Equatable {
    public enum Source: String, Codable, CaseIterable, Sendable {
        case photo, caliper, known
        fileprivate var priority: Int {
            switch self { case .caliper: 0; case .known: 1; case .photo: 2 }
        }
    }
    public let id: CADID
    public var name: String
    public var source: Source
    public var valueMM: Double?
    public var uncertaintyMM: Double
    public var referenceID: CADID?
    public var points: [Point2]
    public static let maximumCount = 512

    public init(id: CADID = CADID(), name: String, source: Source, valueMM: Double? = nil, uncertaintyMM: Double,
                referenceID: CADID? = nil, points: [Point2] = []) {
        self.id = id; self.name = name; self.source = source; self.valueMM = valueMM
        self.uncertaintyMM = uncertaintyMM; self.referenceID = referenceID; self.points = points
    }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["id","name","source","valueMM","uncertaintyMM","referenceID","points"])
        try self.init(id: o.get("id"), name: o.get("name"), source: o.get("source"), valueMM: o.getPresent("valueMM"),
                      uncertaintyMM: o.get("uncertaintyMM"), referenceID: o.getPresent("referenceID"),
                      points: o.get("points", default: []))
    }

    public struct Result: Identifiable, Sendable, Equatable, Encodable {
        public let id: CADID
        public let name: String
        public let valueMM, uncertaintyMM: Double
        public let source: Source
        public let estimated: Bool
        public fileprivate(set) var conflict = false, preferred = false
    }

    public static func resolve(_ measurements: [Self], references: [PhotoReference]) throws -> [Result] {
        guard measurements.count <= maximumCount,
              Set(measurements.map(\.id)).count == measurements.count,
              Set(references.map(\.id)).count == references.count else {
            throw SketchError.invalid("Use unique image and measurement IDs and up to 512 readings.")
        }
        var mappings: [CADID: PhotoMapping] = [:]
        var rows = try measurements.map { measurement -> Result in
            let name = measurement.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let uncertainty = measurement.uncertaintyMM
            guard !name.isEmpty, name.utf8.count <= 256, name == measurement.name,
                  (0...SketchCoordinateSpace.worldLimit).contains(uncertainty) else {
                throw SketchError.invalid("Use a dimension name of up to 256 UTF-8 bytes and nonnegative uncertainty.")
            }
            let length: Double
            if measurement.source == .photo {
                guard measurement.valueMM == nil, uncertainty > 0, measurement.points.count == 2,
                      let ref = references.first(where: { $0.id == measurement.referenceID }),
                      measurement.points.allSatisfy(ref.image.contains) else {
                    throw SketchError.invalid("Pick two points on a saved photo with positive uncertainty for “\(name)”.")
                }
                let mapping = try mappings[ref.id] ?? ref.mapping()
                mappings[ref.id] = mapping
                length = try simd_distance(mapping.checkedWorld(measurement.points[0]), mapping.checkedWorld(measurement.points[1]))
            } else {
                guard let value = measurement.valueMM, measurement.referenceID == nil, measurement.points.isEmpty else {
                    throw SketchError.invalid("Enter a length for “\(name)” without image picks.")
                }
                length = value
            }
            guard (0.001...SketchCoordinateSpace.worldLimit).contains(length) else {
                throw SketchError.invalid("“\(name)” must measure from 0.001 to 100,000 mm.")
            }
            return Result(id: measurement.id, name: name, valueMM: length, uncertaintyMM: uncertainty,
                          source: measurement.source, estimated: measurement.source == .photo)
        }

        // Overlapping intervals have a common intersection. A conflicting
        // group deliberately has no preferred value for a downstream tool.
        let groups = Dictionary(grouping: rows.indices, by: { rows[$0].name.lowercased() })
        for group in groups.values {
            let lower = group.map { rows[$0].valueMM - rows[$0].uncertaintyMM }.max()!
            let upper = group.map { rows[$0].valueMM + rows[$0].uncertaintyMM }.min()!
            if lower > upper + 1e-9 {
                for i in group { rows[i].conflict = true }
            } else if let index = group.min(by: {
                (rows[$0].source.priority, rows[$0].uncertaintyMM, $0) < (rows[$1].source.priority, rows[$1].uncertaintyMM, $1)
            }) {
                rows[index].preferred = true
            }
        }
        return rows
    }
}
