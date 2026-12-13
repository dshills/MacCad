import Foundation

/// Wire, tube or rectangular stock following a helix about +Z. The first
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
    /// Outside diameter for round sections, radial width for a strip.
    public let wireDiameter: Double
    public let pitch: Double
    /// Final axial advance per turn. Pitch varies linearly with turn count.
    public let endPitch: Double?
    public let turns: Double
    public let hand: LeadScrewHand
    /// Start azimuth in radians measured counterclockwise from +X.
    public let phase: Double
    public let wallThickness: Double?
    /// A solid rectangle in the normal plane, with its width along the radius.
    public let stripThickness: Double?

    public static func wallThicknessRange(wireDiameter: Double) -> ClosedRange<Double> {
        0.01...max(0.01, wireDiameter / 2 - 0.01)
    }

    public var tubeInnerDiameter: Double? { wallThickness.map { wireDiameter - 2 * $0 } }

    public var averagePitch: Double { (pitch + finalPitch) / 2 }
    public var rise: Double { averagePitch * turns }
    private var finalPitch: Double { endPitch ?? pitch }
    private var pitchChangePerRadian: Double { (finalPitch - pitch) / (2 * .pi) }
    private var finalDiameter: Double { endMeanDiameter ?? meanDiameter }
    private var radialChange: Double { (finalDiameter - meanDiameter) / 2 }
    public var wireLength: Double {
        let change = hypot(radialChange, pitchChangePerRadian)
        guard change != 0 else { return hypot(.pi * meanDiameter, pitch) * turns }
        let angle = 2 * Double.pi * turns
        let r0 = meanDiameter / 2, r1 = finalDiameter / 2
        let k0 = pitch / (2 * .pi), k1 = finalPitch / (2 * .pi)
        // In the rotating frame velocity is (radial slope, radius, axial slope).
        // Project onto the direction of change to integrate sqrt(p² + q²),
        // where q is constant and p varies linearly.
        let u = radialChange / change, v = pitchChangePerRadian / change
        let p0 = r0 * u + k0 * v, p1 = r1 * u + k1 * v
        let q = hypot(radialChange / angle, r0 * v - k0 * u)
        let sum = hypot(p0, q) + hypot(p1, q)
        // Avoid subtracting nearly equal primitives near a constant winding.
        let algebraic = (sum + (p0 + p1) * (p0 + p1) / sum) / 4
        return angle * (algebraic + q * q * atanh(change / sum) / change)
    }

    /// Conservative coaxial housing and shaft limits for a tapered winding.
    public var outerDiameter: Double {
        guard let stripThickness else { return max(meanDiameter, finalDiameter) + wireDiameter }
        // The outer corners project slightly beyond the radial center of the edge.
        return hypot(meanDiameter + wireDiameter, stripThickness * pitch / hypot(.pi * meanDiameter, pitch))
    }
    public var innerDiameter: Double { min(meanDiameter, finalDiameter) - wireDiameter }

    public var overallHeight: Double {
        // Project the section onto Z using the centerline tangent at each end.
        func projection(_ d: Double, _ localPitch: Double) -> Double {
            let horizontal = hypot(.pi * d, radialChange / turns)
            return horizontal / hypot(horizontal, localPitch)
        }
        let height = stripThickness ?? wireDiameter
        return rise + height / 2 * (projection(meanDiameter, pitch) + projection(finalDiameter, finalPitch))
    }

    public init(meanDiameter: Double, wireDiameter: Double, pitch: Double, turns: Double,
                hand: LeadScrewHand = .right, phase: Double = 0, wallThickness: Double? = nil,
                endMeanDiameter: Double? = nil, endPitch: Double? = nil, stripThickness: Double? = nil) throws {
        if stripThickness != nil && (wallThickness != nil || endMeanDiameter != nil || endPitch != nil) {
            throw ModelInputError("Use a cylindrical, constant-pitch coil for rectangular strip.",
                                  fields: .coilStripThickness)
        }
        let section = stripThickness != nil ? "strip width" : (wallThickness == nil ? "wire diameter" : "tube outer diameter")
        self.meanDiameter = try requireInRange(meanDiameter, Self.meanDiameterRange,
                                               "Enter a mean diameter from 2 to 500 mm.", fields: .coilDiameter)
        self.endMeanDiameter = try endMeanDiameter.map {
            try requireInRange($0, Self.meanDiameterRange, "Enter an end mean diameter from 2 to 500 mm.", fields: .coilEndDiameter)
        }
        self.wireDiameter = try requireInRange(wireDiameter, Self.wireDiameterRange,
                                               "Enter a \(section) from 0.2 to 50 mm.", fields: .coilWire)
        self.pitch = try requireInRange(pitch, Self.pitchRange, "Enter a pitch from 0.25 to 500 mm.", fields: .coilPitch)
        self.endPitch = try endPitch.map {
            try requireInRange($0, Self.pitchRange, "Enter an end pitch from 0.25 to 500 mm.", fields: .coilEndPitch)
        }
        self.turns = try requireInRange(turns, Self.turnsRange, "Enter 0.25 to 40 turns.", fields: .coilTurns)
        self.hand = hand
        self.phase = try requireInRange(phase, Self.phaseRange, "Enter a phase from −360° to 360°.", fields: .coilPhase)
        self.wallThickness = try wallThickness.map {
            try requireInRange($0, Self.wallThicknessRange(wireDiameter: wireDiameter),
                               "Use at least 0.01 mm of wall and leave a bore of at least 0.02 mm.", fields: .coilWall)
        }
        self.stripThickness = try stripThickness.map {
            try requireInRange($0, Self.wireDiameterRange, "Enter a strip thickness from 0.2 to 50 mm.",
                               fields: .coilStripThickness)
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
        if let stripThickness {
            guard stripThickness <= meanDiameter / 2 else {
                throw ModelInputError("Keep the strip thickness at or below half the mean diameter.",
                                      fields: .coilStripThickness, .coilDiameter)
            }
            // At the inner edge, the tilted corners span the largest azimuth.
            // Deduct that fraction of a turn before comparing axial projections.
            let length = hypot(.pi * meanDiameter, pitch)
            let offset = atan2(stripThickness * pitch / length, meanDiameter - wireDiameter)
            let height = stripThickness * .pi * meanDiameter / length
            guard pitch * (1 - offset / .pi) >= height + 0.001 else {
                throw ModelInputError("Increase the pitch or reduce the strip thickness to separate adjacent turns.",
                                      fields: .coilPitch, .coilStripThickness)
            }
            return
        }
        // Bound the change in axial slope so the section stays below the local
        // radius of curvature and both Z extrema occur at the end circles.
        guard abs(pitchChangePerRadian) / (2 * .pi * turns) <= min(meanDiameter, finalDiameter) / 2 else {
            throw ModelInputError("Reduce the pitch change, increase the smaller diameter or add turns.",
                                  fields: .coilPitch, .coilEndPitch, .coilTurns)
        }
        guard adjacentTurnsClear else {
            if finalPitch < pitch {
                throw ModelInputError("Increase the end pitch or reduce the section diameter to separate adjacent turns.",
                                      fields: .coilEndPitch, .coilWire)
            }
            throw ModelInputError("Increase the pitch or reduce the \(section) to separate adjacent turns.", fields: .coilPitch, .coilWire)
        }
    }

    // Two points separated by angle t have squared distance
    // 2 r0 r1 (1 − cos t) + (k t)² where k combines the axial and radial
    // advance per radian. Using the smaller pitch and smaller endpoint radius gives
    // a conservative lower bound. The closest points on neighboring
    // turns are slightly less than one turn apart. On the last quarter
    // turn the derivative is monotone. Earlier points are radially clear
    // since the wire diameter is at most r. Later turns have greater advance.
    private var adjacentTurnsClear: Bool {
        let advance = hypot(min(pitch, finalPitch), radialChange / turns)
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
                                                           "phase", "wallThickness", "endMeanDiameter", "endPitch", "stripThickness"])
        try self.init(meanDiameter: object.get("meanDiameter"), wireDiameter: object.get("wireDiameter"),
                      pitch: object.get("pitch"), turns: object.get("turns"), hand: object.get("hand"), phase: object.get("phase"),
                      wallThickness: object.getPresent("wallThickness"), endMeanDiameter: object.getPresent("endMeanDiameter"),
                      endPitch: object.getPresent("endPitch"), stripThickness: object.getPresent("stripThickness"))
    }
}
