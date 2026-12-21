import MacCadSketch

extension GeometryService {
    /// Right-hand, single-start trapezoidal 12 × 4 test pair with real flanks.
    /// Both parts sit on Z = 0 and share the origin. Place them separately on
    /// the plate. Clearance is radial. This is not a certified thread class.
    public func threadCoupon(clearance: Double) async throws -> (male: Solid, female: Solid) {
        let screw = try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 12, pitch: 4,
                                             starts: 1, hand: .right, length: 24)
        let nut = try MatchingNutParameters(length: 20, radialClearance: clearance)
        try nut.validate(for: screw)
        let male = try await leadScrew(screw, id: CADID())
        let female = try await matchingNut(nut, for: male, screw: screw, id: CADID())
        return (male, female)
    }
}
