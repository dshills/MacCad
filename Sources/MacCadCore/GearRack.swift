import Foundation
import MacCadSketch

/// Rack for an unshifted pinion of the same transverse module and pressure angle.
/// The pitch line runs along sketch X at Y = 0. Teeth point toward +Y.
public struct GearRackParameters: Codable, Equatable, Sendable {
    public static let teethRange = 2...120
    public static let moduleRange = SpurGearParameters.moduleRange
    public static let faceWidthRange = SpurGearParameters.faceWidthRange
    public static let baseThicknessRange = 0.1...1000.0
    public static let travelRange = -10_000.0...10_000.0
    public static let extensionRange = 0.0...1000.0
    public static let pressureAngle = SpurGearParameters.pressureAngle
    public static let pressureAngleRange = SpurGearParameters.pressureAngleRange
    public static let helixAngleRange = SpurGearParameters.helixAngleRange

    public let teeth: Int
    public let module: Double
    public let faceWidth: Double
    /// Backing material measured from the tooth roots to the underside.
    public let baseThickness: Double
    /// Total width removed from each tooth at the pitch line.
    public let toothThinning: Double
    /// Signed X coordinate of the toothed span's midpoint, in millimeters.
    public let travel: Double
    public let pressureAngleRadians: Double
    /// Extra backing beyond the toothed span at the left (−X) and right (+X) ends.
    public let leftExtension: Double
    public let rightExtension: Double
    /// Signed angle from +Z toward +X at the start of the rack face.
    public let helixAngle: Double
    public let herringbone: Bool
    public var spanShift: Double { (herringbone ? faceWidth / 2 : faceWidth) * tan(helixAngle) }

    public var circularPitch: Double { .pi * module }
    public var basePitch: Double { circularPitch * cos(pressureAngleRadians) }
    public var toothedLength: Double { Double(teeth) * circularPitch }
    public var length: Double { toothedLength + leftExtension + rightExtension + abs(spanShift) }
    public var leftEnd: Double { travel - toothedLength / 2 - leftExtension + min(0, spanShift) }
    public var rightEnd: Double { travel + toothedLength / 2 + rightExtension + max(0, spanShift) }
    public var overallHeight: Double { baseThickness + 2.25 * module }
    public var pitchToothThickness: Double { circularPitch / 2 - toothThinning }

    public init(teeth: Int, module: Double, faceWidth: Double, baseThickness: Double,
                toothThinning: Double = 0, travel: Double = 0, pressureAngleRadians: Double = Self.pressureAngle,
                leftExtension: Double = 0, rightExtension: Double = 0, helixAngle: Double = 0, herringbone: Bool = false) throws {
        guard Self.teethRange.contains(teeth) else {
            throw ModelInputError("Choose 2 to 120 rack teeth.", fields: .gearTeeth)
        }
        self.teeth = teeth
        self.module = try requireInRange(module, Self.moduleRange, "Enter a module from 0.5 to 5 mm.", fields: .gearModule)
        self.faceWidth = try requireInRange(faceWidth, Self.faceWidthRange, "Enter a face width from 0.1 to 1,000 mm.", fields: .amount)
        self.baseThickness = try requireInRange(baseThickness, Self.baseThicknessRange,
                                               "Enter a base thickness from 0.1 to 1,000 mm.", fields: .rackBase)
        self.toothThinning = try requireInRange(toothThinning, SpurGearParameters.toothThinningRange(module: module),
                                               "Enter tooth thinning from zero to one quarter of the module.", fields: .gearThinning)
        self.travel = try requireInRange(travel, Self.travelRange, "Enter travel from −10,000 to 10,000 mm.", fields: .rackTravel)
        self.pressureAngleRadians = try requireInRange(pressureAngleRadians, Self.pressureAngleRange,
                                                      "Enter a pressure angle from 14.5° to 25°.", fields: .gearPressure)
        self.leftExtension = try requireInRange(leftExtension, Self.extensionRange,
                                               "Enter a left extension from 0 to 1,000 mm.", fields: .rackLeftExtension)
        self.rightExtension = try requireInRange(rightExtension, Self.extensionRange,
                                                "Enter a right extension from 0 to 1,000 mm.", fields: .rackRightExtension)
        self.helixAngle = try requireInRange(helixAngle, Self.helixAngleRange,
                                            "Enter a helix angle from −45° to 45°.", fields: .gearHelix)
        self.herringbone = herringbone
        // Check each tip and the unextended end land, half of a normal root gap.
        let slope = tan(pressureAngleRadians), minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard pitchToothThickness - 2 * module * slope >= minimum,
              (circularPitch - pitchToothThickness) / 2 - 1.25 * module * slope >= minimum else {
            throw ModelInputError("Adjust the pressure angle or thinning to leave at least 0.001 mm at each rack tip and end land.",
                                  fields: .gearPressure, .gearThinning)
        }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["teeth", "module", "faceWidth", "baseThickness", "toothThinning",
                                                           "travel", "pressureAngleRadians", "leftExtension", "rightExtension",
                                                           "helixAngle", "herringbone"])
        try self.init(teeth: object.get("teeth"), module: object.get("module"), faceWidth: object.get("faceWidth"),
                      baseThickness: object.get("baseThickness"), toothThinning: object.getPresent("toothThinning") ?? 0,
                      travel: object.getPresent("travel") ?? 0,
                      pressureAngleRadians: object.getPresent("pressureAngleRadians") ?? Self.pressureAngle,
                      leftExtension: object.getPresent("leftExtension") ?? 0,
                      rightExtension: object.getPresent("rightExtension") ?? 0,
                      helixAngle: object.getPresent("helixAngle") ?? 0, herringbone: object.getPresent("herringbone") ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(teeth, forKey: "teeth")
        try object.encode(module, forKey: "module")
        try object.encode(faceWidth, forKey: "faceWidth")
        try object.encode(baseThickness, forKey: "baseThickness")
        if toothThinning != 0 { try object.encode(toothThinning, forKey: "toothThinning") }
        if travel != 0 { try object.encode(travel, forKey: "travel") }
        if pressureAngleRadians != Self.pressureAngle { try object.encode(pressureAngleRadians, forKey: "pressureAngleRadians") }
        if leftExtension != 0 { try object.encode(leftExtension, forKey: "leftExtension") }
        if rightExtension != 0 { try object.encode(rightExtension, forKey: "rightExtension") }
        if helixAngle != 0 { try object.encode(helixAngle, forKey: "helixAngle") }
        if herringbone { try object.encode(true, forKey: "herringbone") }
    }

    func profile(id: CADID) throws -> SketchDraft {
        let root = -1.25 * module, tip = module, bottom = root - baseThickness
        // Lengthen the existing lands, preserving every tooth and reference
        // even when either extension returns to zero.
        let left = leftEnd, right = rightEnd
        let slope = tan(pressureAngleRadians)
        let halfRoot = pitchToothThickness / 2 - root * slope
        let halfTip = pitchToothThickness / 2 - tip * slope
        let start = Point2(left, bottom)
        var current = start, entities: [SketchEntity] = []
        entities.reserveCapacity(4 * teeth + 4)
        func line(to end: Point2, role: String) {
            let key = CADID.derived(from: "org.maccad.gear-rack/\(id)/\(role)")
            entities.append(SketchEntity(.line(current, end), id: key))
            current = end
        }
        line(to: Point2(right, bottom), role: "bottom")
        line(to: Point2(right, root), role: "right")
        // Walk counterclockwise. Number teeth from the left and keep the two
        // terminal lands distinct from the spaces between adjacent teeth.
        for tooth in (0..<teeth).reversed() {
            try Task.checkCancellation()
            let center = travel + (Double(tooth) - Double(teeth - 1) / 2) * circularPitch
            line(to: Point2(center + halfRoot, root), role: tooth == teeth - 1 ? "right-land" : "\(tooth)/gap")
            line(to: Point2(center + halfTip, tip), role: "\(tooth)/right")
            line(to: Point2(center - halfTip, tip), role: "\(tooth)/tip")
            line(to: Point2(center - halfRoot, root), role: "\(tooth)/left")
        }
        line(to: Point2(left, root), role: "left-land")
        line(to: start, role: "left")
        return SketchDraft(entities: entities)
    }
}
