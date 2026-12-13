import Foundation
import MacCadSketch

/// Catalog sizing for a hole shaft and, for a socket head, its flush seat.
public struct HolePreset: Codable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case clearance, tapDrill, socketHeadClearance

        public var label: String {
            switch self {
            case .clearance: "Clearance"
            case .tapDrill: "Tap Drill"
            case .socketHeadClearance: "Socket Head Clearance"
            }
        }
    }

    public enum Size: String, CaseIterable, Codable, Hashable, Sendable {
        case m2, m2_5 = "m2.5", m3, m4, m5, m6, m8, m10
        case unc4_40 = "4-40", unc6_32 = "6-32", unc8_32 = "8-32", unc10_24 = "10-24", unf10_32 = "10-32"
        case uncQuarter20 = "1/4-20", unfQuarter28 = "1/4-28", uncFiveSixteenths18 = "5/16-18"

        public enum Series: String, CaseIterable, Hashable, Sendable {
            case metricCoarse, unc, unf

            public var label: String {
                switch self { case .metricCoarse: "Metric Coarse"; case .unc: "UNC"; case .unf: "UNF" }
            }
        }

        public struct SocketHead: Equatable, Sendable {
            public let diameter: Double
            public let height: Double
            public let socketAcrossFlats: Double
            public let socketDepth: Double

            fileprivate init(_ dimensions: (Double, Double, Double, Double), scale: Double = 1) {
                diameter = dimensions.0 * scale
                height = dimensions.1 * scale
                socketAcrossFlats = dimensions.2 * scale
                socketDepth = dimensions.3 * scale
            }
        }

        public var series: Series { dimensions.series }
        public var label: String { dimensions.label }
        public var unit: LengthUnit { dimensions.unit }
        /// Catalog dimensions in millimeters regardless of the display units.
        public var nominalDiameter: Double { dimensions.nominalDiameter }
        public var pitch: Double { dimensions.pitch }
        public var socketHead: SocketHead { dimensions.socketHead }

        fileprivate func diameter(for kind: Kind) -> Double {
            switch kind {
            case .clearance, .socketHeadClearance: dimensions.clearance
            case .tapDrill: dimensions.tapDrill
            }
        }

        private struct Dimensions {
            typealias Head = (diameter: Double, height: Double, acrossFlats: Double, depth: Double)

            let series: Series
            let label: String
            let unit: LengthUnit
            let nominalDiameter: Double
            let pitch: Double
            let clearance: Double
            let tapDrill: Double
            let socketHead: SocketHead

            init(series: Series, label: String, unit: LengthUnit, diameter: Double, pitch: Double,
                 clearance: Double, tapDrill: Double, head: Head) {
                let scale = unit.multiplier
                self.series = series
                self.label = label
                self.unit = unit
                nominalDiameter = diameter * scale
                self.pitch = pitch * scale
                self.clearance = clearance * scale
                self.tapDrill = tapDrill * scale
                socketHead = SocketHead(head, scale: scale)
            }

            static func metric(_ size: String, _ diameter: Double, _ pitch: Double, _ clearance: Double,
                               _ tapDrill: Double, _ head: Head) -> Self {
                let pitchLabel = String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), pitch)
                return .init(series: .metricCoarse, label: "M\(size) × \(pitchLabel)", unit: .mm,
                             diameter: diameter, pitch: pitch, clearance: clearance, tapDrill: tapDrill, head: head)
            }

            static func inch(_ size: String, _ diameter: Double, _ tpi: Int, _ series: Series,
                             _ clearance: Double, _ tapDrill: Double, _ head: Head) -> Self {
                .init(series: series, label: "\(size)-\(tpi) \(series.label)", unit: .inch,
                      diameter: diameter, pitch: 1 / Double(tpi), clearance: clearance, tapDrill: tapDrill, head: head)
            }
        }

        // Selected metric coarse and Unified inch entries from the PlainCAD hardware catalog.
        private var dimensions: Dimensions {
            switch self {
            case .m2: .metric("2", 2, 0.4, 2.4, 1.6, (3.8, 2, 1.5, 1))
            case .m2_5: .metric("2.5", 2.5, 0.45, 2.9, 2.05, (4.5, 2.5, 2, 1.25))
            case .m3: .metric("3", 3, 0.5, 3.4, 2.5, (5.5, 3, 2.5, 1.5))
            case .m4: .metric("4", 4, 0.7, 4.5, 3.3, (7, 4, 3, 2))
            case .m5: .metric("5", 5, 0.8, 5.5, 4.2, (8.5, 5, 4, 2.5))
            case .m6: .metric("6", 6, 1, 6.6, 5, (10, 6, 5, 3))
            case .m8: .metric("8", 8, 1.25, 9, 6.8, (13, 8, 6, 4))
            case .m10: .metric("10", 10, 1.5, 11, 8.5, (16, 10, 8, 5))
            case .unc4_40: .inch("#4", 0.112, 40, .unc, 0.136, 0.089, (0.183, 0.112, 0.09375, 0.051))
            case .unc6_32: .inch("#6", 0.138, 32, .unc, 0.1695, 0.1065, (0.226, 0.138, 0.109375, 0.064))
            case .unc8_32: .inch("#8", 0.164, 32, .unc, 0.1935, 0.136, (0.27, 0.164, 0.140625, 0.077))
            case .unc10_24: .inch("#10", 0.19, 24, .unc, 0.221, 0.1495, (0.312, 0.19, 0.15625, 0.09))
            case .unf10_32: .inch("#10", 0.19, 32, .unf, 0.221, 0.159, (0.312, 0.19, 0.15625, 0.09))
            case .uncQuarter20: .inch("1/4", 0.25, 20, .unc, 0.28125, 0.201, (0.375, 0.25, 0.1875, 0.12))
            case .unfQuarter28: .inch("1/4", 0.25, 28, .unf, 0.28125, 0.213, (0.375, 0.25, 0.1875, 0.12))
            case .uncFiveSixteenths18: .inch("5/16", 0.3125, 18, .unc, 0.34375, 0.257, (0.469, 0.3125, 0.25, 0.151))
            }
        }
    }

    public let size: Size
    public let kind: Kind
    public var diameter: Double { size.diameter(for: kind) }
    public var label: String { "\(size.label) \(kind.label.lowercased())" }

    /// Give the head the same diametral clearance as the shaft, with the
    /// top of the catalog head flush against the hole's starting plane.
    public var socketHeadEntrance: HoleParameters.Entrance? {
        guard kind == .socketHeadClearance else { return nil }
        let head = size.socketHead
        return .counterbore(diameter: head.diameter + (diameter - size.nominalDiameter), depth: head.height)
    }

    public init(size: Size, kind: Kind) {
        self.size = size
        self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["size", "kind"])
        try self.init(size: object.get("size"), kind: object.get("kind"))
    }
}

public struct SocketHeadFastenerParameters: Codable, Equatable, Sendable {
    public static let lengthRange = 0.1...1000.0

    public let size: HolePreset.Size
    /// Shaft length below the head in millimeters.
    public let length: Double
    /// Align the underside of the head to the plane adjoining the feature's circular edge.
    /// An unplaced blank keeps its underside at Z = 0 and its shaft along −Z.
    public let seatAlignment: RigidTransform.FaceAlignment?

    public init(size: HolePreset.Size, length: Double, seatAlignment: RigidTransform.FaceAlignment? = nil) throws {
        if let seatAlignment, seatAlignment.referenceKind != .circularEdge {
            throw ModelInputError("Choose a circular seat edge for the socket head.", fields: .support)
        }
        self.size = size
        self.length = try requireInRange(length, Self.lengthRange,
                                         "Enter a length below the head from 0.1 to 1000 mm.", fields: .amount)
        self.seatAlignment = seatAlignment
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["size", "length", "seatAlignment"])
        try self.init(size: object.get("size"), length: object.get("length"), seatAlignment: object.getPresent("seatAlignment"))
    }
}
