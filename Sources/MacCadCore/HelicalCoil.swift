import Foundation

/// A round wire or open tube following a cylindrical or conical helix about +Z. The first
/// section is centered at z = 0. Both ends are normal to the centerline.
public struct HelicalCoilParameters: Codable, Equatable, Sendable {
    public static let meanDiameterRange = 2.0...500.0
    public static let wireDiameterRange = 0.2...50.0
    public static let pitchRange = 0.25...500.0
    public static let turnsRange = 0.25...40.0
    public static let maximumRise = 10_000.0
    public static let phaseRange = (-2 * Double.pi)...(2 * Double.pi)

    public let meanDiameter: Double
    /// With an explicit end, the mean diameter varies linearly with turn count.
    /// Equal diameters keep the second control available for later edits.
    public let endMeanDiameter: Double?
    /// Outside diameter of the wire or tube, independent of the wall thickness.
    public let wireDiameter: Double
    public let pitch: Double
    public let turns: Double
    public let hand: LeadScrewHand
    /// Start azimuth in radians measured counterclockwise from +X.
    public let phase: Double
    public let wallThickness: Double?

    public static func wallThicknessRange(wireDiameter: Double) -> ClosedRange<Double> {
        0.01...max(0.01, wireDiameter / 2 - 0.01)
    }

    public var tubeInnerDiameter: Double? { wallThickness.map { wireDiameter - 2 * $0 } }

    public var rise: Double { pitch * turns }
    private var finalDiameter: Double { endMeanDiameter ?? meanDiameter }
    private var radialChange: Double { (finalDiameter - meanDiameter) / 2 }
    private var lengthPerTurn: Double { hypot(.pi * meanDiameter, pitch) }
    public var wireLength: Double {
        let change = radialChange
        guard change != 0 else { return lengthPerTurn * turns }
        let angle = 2 * Double.pi * turns
        let step = hypot(change, rise) / angle
        let r0 = meanDiameter / 2, r1 = finalDiameter / 2
        let sum = hypot(r0, step) + hypot(r1, step)
        // Integrate sqrt(r² + step²) over the linear radius ramp. Express
        // the difference of inverse hyperbolic sines as one atanh so nearly
        // equal diameters retain the same precision as a cylindrical coil.
        let algebraic = (sum + (r0 + r1) * (r0 + r1) / sum) / 4
        return angle * (algebraic + step * step * atanh(change / sum) / change)
    }

    /// Conservative coaxial housing and shaft limits for a tapered winding.
    public var outerDiameter: Double { max(meanDiameter, finalDiameter) + wireDiameter }
    public var innerDiameter: Double { min(meanDiameter, finalDiameter) - wireDiameter }

    public var overallHeight: Double {
        guard radialChange != 0 else { return rise + wireDiameter * (.pi * meanDiameter / lengthPerTurn) }
        // Project each end circle onto Z using its own centerline tangent.
        func projection(_ d: Double) -> Double {
            let horizontal = hypot(.pi * d, radialChange / turns)
            return horizontal / hypot(horizontal, pitch)
        }
        return rise + wireDiameter / 2 * (projection(meanDiameter) + projection(finalDiameter))
    }

    public init(meanDiameter: Double, wireDiameter: Double, pitch: Double, turns: Double,
                hand: LeadScrewHand = .right, phase: Double = 0, wallThickness: Double? = nil,
                endMeanDiameter: Double? = nil) throws {
        let section = wallThickness == nil ? "wire diameter" : "tube outer diameter"
        self.meanDiameter = try requireInRange(meanDiameter, Self.meanDiameterRange,
                                               "Enter a mean diameter from 2 to 500 mm.", fields: .coilDiameter)
        self.endMeanDiameter = try endMeanDiameter.map {
            try requireInRange($0, Self.meanDiameterRange, "Enter an end mean diameter from 2 to 500 mm.", fields: .coilEndDiameter)
        }
        self.wireDiameter = try requireInRange(wireDiameter, Self.wireDiameterRange,
                                               "Enter a \(section) from 0.2 to 50 mm.", fields: .coilWire)
        self.pitch = try requireInRange(pitch, Self.pitchRange, "Enter a pitch from 0.25 to 500 mm.", fields: .coilPitch)
        self.turns = try requireInRange(turns, Self.turnsRange, "Enter 0.25 to 40 turns.", fields: .coilTurns)
        self.hand = hand
        self.phase = try requireInRange(phase, Self.phaseRange, "Enter a phase from −360° to 360°.", fields: .coilPhase)
        self.wallThickness = try wallThickness.map {
            try requireInRange($0, Self.wallThicknessRange(wireDiameter: wireDiameter),
                               "Use at least 0.01 mm of wall and leave a bore of at least 0.02 mm.", fields: .coilWall)
        }
        guard wireDiameter <= meanDiameter / 2 else {
            throw ModelInputError("Keep the \(section) at or below half the mean diameter.", fields: .coilWire, .coilDiameter)
        }
        guard wireDiameter <= finalDiameter / 2 else {
            throw ModelInputError("Keep the \(section) at or below half the end mean diameter.", fields: .coilWire, .coilEndDiameter)
        }
        guard rise <= Self.maximumRise else {
            throw ModelInputError("Reduce the pitch or turn count to keep the rise within 10,000 mm.", fields: .coilPitch, .coilTurns)
        }
        guard adjacentTurnsClear else {
            throw ModelInputError("Increase the pitch or reduce the \(section) to separate adjacent turns.", fields: .coilPitch, .coilWire)
        }
    }

    // Two points separated by angle t have squared distance
    // 2 r0 r1 (1 − cos t) + (k t)² where k combines the axial and radial
    // advance per radian. Using the smaller endpoint radius for both gives
    // a conservative lower bound. The closest points on neighboring
    // turns are slightly less than one turn apart. On the last quarter
    // turn the derivative is monotone. Earlier points are radially clear
    // since the wire diameter is at most r. Later turns have greater advance.
    private var adjacentTurnsClear: Bool {
        let advance = hypot(pitch, radialChange / turns)
        guard turns > 0.75, advance < 2 * wireDiameter else { return true }
        let radius = min(meanDiameter, finalDiameter) / 2, k = advance / (2 * .pi)
        var low = 1.5 * Double.pi, high = min(turns, 1) * 2 * .pi
        for _ in 0..<48 {
            let t = (low + high) / 2
            if radius * radius * sin(t) + k * k * t < 0 { low = t } else { high = t }
        }
        return hypot(2 * radius * sin(high / 2), k * high) >= wireDiameter + 0.001
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["meanDiameter", "wireDiameter", "pitch", "turns", "hand",
                                                           "phase", "wallThickness", "endMeanDiameter"])
        try self.init(meanDiameter: object.get("meanDiameter"), wireDiameter: object.get("wireDiameter"),
                      pitch: object.get("pitch"), turns: object.get("turns"), hand: object.get("hand"), phase: object.get("phase"),
                      wallThickness: object.getPresent("wallThickness"), endMeanDiameter: object.getPresent("endMeanDiameter"))
    }
}
