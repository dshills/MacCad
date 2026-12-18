import Foundation

public enum LeadScrewFamily: String, Codable, CaseIterable, Sendable {
    case trapezoidal, acme

    public var title: String { self == .acme ? "Acme" : "Trapezoidal" }
}

public enum LeadScrewHand: String, Codable, CaseIterable, Sendable {
    case right, left

    public var title: String { self == .right ? "Right Hand" : "Left Hand" }
}

public struct LeadScrewParameters: Codable, Equatable, Sendable {
    public static let pitchRange = 0.5...6.0
    public static let diameterRange = 1.5...50.0
    public static let startsRange = 1...4
    public static let lengthRange = 2.5...84.0

    public let family: LeadScrewFamily
    public let nominalDiameter: Double
    public let pitch: Double
    public let starts: Int
    public let hand: LeadScrewHand
    public let length: Double

    public var lead: Double { pitch * Double(starts) }
    var maximumNutPitches: Double { starts >= 3 ? 6 : 8 }
    // Major radius + nut outer radius + one pitch of gap between the parts.
    var nutRestOffset: Double { nominalDiameter + 2 * pitch }

    public init(family: LeadScrewFamily, nominalDiameter: Double, pitch: Double,
                starts: Int, hand: LeadScrewHand, length: Double) throws {
        guard Self.startsRange.contains(starts) else {
            throw ModelInputError("Choose one to four thread starts.", fields: .leadStarts)
        }
        self.pitch = try requireInRange(pitch, Self.pitchRange, "Enter a pitch from 0.5 to 6 mm.", fields: .threadPitch)
        guard Self.diameterRange.contains(nominalDiameter), nominalDiameter / pitch >= 3 - 1e-9 else {
            throw ModelInputError("Enter a diameter at least three pitches and at most 50 mm.", fields: .threadDiameter)
        }
        let maximumPitches = starts >= 3 ? 10 : 14
        let lengthInPitches = length / pitch
        guard Self.lengthRange.contains(length), lengthInPitches >= 5 - 1e-9,
              lengthInPitches <= Double(maximumPitches) + 1e-9 else {
            throw ModelInputError("Enter a shaft length from 5 to \(maximumPitches) pitches for these starts.", fields: .threadLength)
        }
        self.family = family; self.nominalDiameter = nominalDiameter
        self.starts = starts; self.hand = hand; self.length = length
    }

    private static let allowedKeys: Set<String> = ["family", "nominalDiameter", "pitch", "starts", "hand", "length"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(family: o.get("family"), nominalDiameter: o.get("nominalDiameter"), pitch: o.get("pitch"),
                      starts: o.get("starts"), hand: o.get("hand"), length: o.get("length"))
    }
}

public struct MatchingNutParameters: Codable, Equatable, Sendable {
    public static let lengthRange = 2.375...48.0
    public static let clearanceRange = 0.0125...0.6

    public let length: Double
    public let radialClearance: Double

    public init(length: Double, radialClearance: Double) throws {
        self.length = try requireInRange(length, Self.lengthRange, "Enter a nut length from 2.375 to 48 mm.",
                                        fields: .threadLength)
        self.radialClearance = try requireInRange(radialClearance, Self.clearanceRange,
                                                  "Enter a radial clearance from 0.0125 to 0.6 mm.", fields: .nutClearance)
    }

    private static let allowedKeys: Set<String> = ["length", "radialClearance"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(length: o.get("length"), radialClearance: o.get("radialClearance"))
    }

    public func validate(for screw: LeadScrewParameters) throws {
        let lengthInPitches = length / screw.pitch, clearanceInPitches = radialClearance / screw.pitch
        let tolerance = 1e-9
        guard lengthInPitches >= 4.75 - tolerance, lengthInPitches <= screw.maximumNutPitches + tolerance else {
            throw ModelInputError("Enter a nut length from 4.75 to \(Int(screw.maximumNutPitches)) pitches for this screw.",
                                  fields: .threadLength)
        }
        guard screw.length / screw.pitch - lengthInPitches >= 1 - tolerance else {
            throw ModelInputError("The screw must be at least one pitch longer than the nut.", fields: .threadLength)
        }
        guard clearanceInPitches >= 0.025 - tolerance, clearanceInPitches <= 0.1 + tolerance else {
            throw ModelInputError("Enter a radial clearance between 2.5% and 10% of the screw pitch.", fields: .nutClearance)
        }
    }
}
