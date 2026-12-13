import Foundation

/// A solid round wire following a cylindrical helix about +Z. The first
/// section is centered at z = 0. Both ends are normal to the centerline.
public struct HelicalCoilParameters: Codable, Equatable, Sendable {
    public static let meanDiameterRange = 2.0...500.0
    public static let wireDiameterRange = 0.2...50.0
    public static let pitchRange = 0.25...500.0
    public static let turnsRange = 0.25...40.0
    public static let maximumRise = 10_000.0
    public static let phaseRange = (-2 * Double.pi)...(2 * Double.pi)

    public let meanDiameter: Double
    public let wireDiameter: Double
    public let pitch: Double
    public let turns: Double
    public let hand: LeadScrewHand
    /// Start azimuth in radians measured counterclockwise from +X.
    public let phase: Double

    public var rise: Double { pitch * turns }
    private var lengthPerTurn: Double { hypot(.pi * meanDiameter, pitch) }
    public var wireLength: Double { lengthPerTurn * turns }
    public var outerDiameter: Double { meanDiameter + wireDiameter }
    public var innerDiameter: Double { meanDiameter - wireDiameter }
    public var overallHeight: Double { rise + wireDiameter * (.pi * meanDiameter / lengthPerTurn) }

    public init(meanDiameter: Double, wireDiameter: Double, pitch: Double, turns: Double,
                hand: LeadScrewHand = .right, phase: Double = 0) throws {
        self.meanDiameter = try requireInRange(meanDiameter, Self.meanDiameterRange,
                                               "Enter a mean diameter from 2 to 500 mm.", fields: .coilDiameter)
        self.wireDiameter = try requireInRange(wireDiameter, Self.wireDiameterRange,
                                               "Enter a wire diameter from 0.2 to 50 mm.", fields: .coilWire)
        self.pitch = try requireInRange(pitch, Self.pitchRange, "Enter a pitch from 0.25 to 500 mm.", fields: .coilPitch)
        self.turns = try requireInRange(turns, Self.turnsRange, "Enter 0.25 to 40 turns.", fields: .coilTurns)
        self.hand = hand
        self.phase = try requireInRange(phase, Self.phaseRange, "Enter a phase from −360° to 360°.", fields: .coilPhase)
        guard wireDiameter <= meanDiameter / 2 else {
            throw ModelInputError("Keep the wire diameter at or below half the mean diameter.", fields: .coilWire, .coilDiameter)
        }
        guard rise <= Self.maximumRise else {
            throw ModelInputError("Reduce the pitch or turn count to keep the rise within 10,000 mm.", fields: .coilPitch, .coilTurns)
        }
        guard adjacentTurnsClear else {
            throw ModelInputError("Increase the pitch or reduce the wire diameter to separate adjacent turns.", fields: .coilPitch, .coilWire)
        }
    }

    // Two points separated by angle t have squared distance
    // 2 r² (1 − cos t) + (k t)². The closest points on neighboring
    // turns are slightly less than one turn apart. On the last quarter
    // turn the derivative is monotone. Earlier points are radially clear
    // since the wire diameter is at most r. Later turns are axially clear.
    private var adjacentTurnsClear: Bool {
        guard turns > 0.75, pitch < 2 * wireDiameter else { return true }
        let radius = meanDiameter / 2, k = pitch / (2 * .pi)
        var low = 1.5 * Double.pi, high = min(turns, 1) * 2 * .pi
        for _ in 0..<48 {
            let t = (low + high) / 2
            if radius * radius * sin(t) + k * k * t < 0 { low = t } else { high = t }
        }
        return hypot(meanDiameter * sin(high / 2), k * high) >= wireDiameter + 0.001
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["meanDiameter", "wireDiameter", "pitch", "turns", "hand", "phase"])
        try self.init(meanDiameter: object.get("meanDiameter"), wireDiameter: object.get("wireDiameter"),
                      pitch: object.get("pitch"), turns: object.get("turns"), hand: object.get("hand"), phase: object.get("phase"))
    }
}
