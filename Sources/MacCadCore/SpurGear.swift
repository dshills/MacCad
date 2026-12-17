import Foundation
import MacCadSketch

/// Spur or helical gear with transverse module and pressure angle.
/// External flanks below the base circle continue radially to a sharp root.
public struct SpurGearParameters: Codable, Equatable, Sendable {
    /// A straight, through keyseat. Depth is measured outward from the
    /// bore radius, angle from local +X, independent of the tooth phase.
    public struct Keyway: Codable, Equatable, Sendable {
        public let width: Double
        public let depth: Double
        public let angle: Double

        public init(width: Double, depth: Double, angle: Double = 0) {
            self.width = width
            self.depth = depth
            self.angle = angle
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.wireContainer(requiring: ["width", "depth", "angle"])
            try self.init(width: object.get("width"), depth: object.get("depth"), angle: object.get("angle"))
        }
    }

    public let keyway: Keyway?
    /// Integral cylindrical stock beyond the start (−Z) and end (+Z) faces.
    public struct Hub: Codable, Equatable, Sendable {
        public let diameter: Double
        public let start: Double
        public let end: Double

        public init(diameter: Double, start: Double = 0, end: Double = 0) {
            self.diameter = diameter
            self.start = start
            self.end = end
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.wireContainer(requiring: ["diameter", "start", "end"])
            try self.init(diameter: object.get("diameter"), start: object.get("start"), end: object.get("end"))
        }
    }

    public let hub: Hub?
    public let spokes: Spokes?

    /// Parallel-sided radial spokes separated by through windows with
    /// tangent corner arcs. The first centerline is clocked from local +X.
    public struct Spokes: Codable, Equatable, Sendable {
        public static let countRange = 3...16
        public let count: Int
        public let width, innerDiameter, outerDiameter, cornerRadius, angle: Double
        private var pitch: Double { 2 * .pi / Double(count) }
        private var offset: Double { width / 2 + cornerRadius }
        private var innerCenter: Double { innerDiameter / 2 + cornerRadius }
        private var outerCenter: Double { outerDiameter / 2 - cornerRadius }

        public init(count: Int, width: Double, innerDiameter: Double, outerDiameter: Double,
                    cornerRadius: Double, angle: Double = 0) throws {
            self.count = count
            self.width = width
            self.innerDiameter = innerDiameter
            self.outerDiameter = outerDiameter
            self.cornerRadius = cornerRadius
            self.angle = angle
            guard Self.countRange.contains(count) else {
                throw ModelInputError("Choose 3 to 16 spokes.", fields: .gearSpokeCount)
            }
            guard SpurGearParameters.phaseRange.contains(angle) else {
                throw ModelInputError("Enter a spoke angle from −360° to 360°.", fields: .gearSpokeAngle)
            }
            guard width.isFinite, width >= 0.1, cornerRadius.isFinite, cornerRadius >= 0.1 else {
                throw ModelInputError("Use at least 0.1 mm for the spoke width and corner radius.",
                                      fields: .gearSpokeWidth, .gearSpokeRadius)
            }
            guard innerDiameter >= 0.2, outerDiameter.isFinite, outerCenter - innerCenter >= 0.1 else {
                throw ModelInputError("Leave at least 0.1 mm between the inner and outer corner arcs.",
                                      fields: .gearSpokeInner, .gearSpokeOuter, .gearSpokeRadius)
            }
            // Each fillet center is a corner radius away from the straight
            // side and the circular wall. Keep a real arc between neighbors.
            guard offset < innerCenter, innerDiameter * (pitch / 2 - asin(offset / innerCenter)) >= 0.1 else {
                throw ModelInputError("The spokes crowd the inner circle. Reduce count, width or radius, or enlarge the inner diameter.",
                                      fields: .gearSpokeCount, .gearSpokeWidth, .gearSpokeRadius, .gearSpokeInner)
            }
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.wireContainer(requiring: ["count", "width", "innerDiameter", "outerDiameter", "cornerRadius", "angle"])
            try self.init(count: object.get("count"), width: object.get("width"), innerDiameter: object.get("innerDiameter"),
                          outerDiameter: object.get("outerDiameter"), cornerRadius: object.get("cornerRadius"), angle: object.get("angle"))
        }

        func windows(id: CADID) -> SketchDraft {
            let inner = asin(offset / innerCenter), outer = asin(offset / outerCenter)
            let quarter = Double.pi / 2
            func radial(_ a: Double) -> Point2 { Point2(cos(a), sin(a)) }
            var entities: [SketchEntity] = []
            for index in 0..<count {
                let a = angle + Double(index) * pitch, b = a + pitch
                let ai = innerCenter * radial(a + inner), ao = outerCenter * radial(a + outer)
                let bi = innerCenter * radial(b - inner), bo = outerCenter * radial(b - outer)
                let left = cornerRadius * radial(a - quarter), right = cornerRadius * radial(b + quarter)
                // Walk from one spoke to the next along the outside and
                // return clockwise along the inner circle.
                let curves: [Curve] = [
                    .line(ai + left, ao + left),
                    .arc(center: ao, radius: cornerRadius, startAngle: a - quarter, sweep: quarter + outer),
                    .arc(center: .zero, radius: outerDiameter / 2, startAngle: a + outer, sweep: pitch - 2 * outer),
                    .arc(center: bo, radius: cornerRadius, startAngle: b - outer, sweep: quarter + outer),
                    .line(bo + right, bi + right),
                    .arc(center: bi, radius: cornerRadius, startAngle: b + quarter, sweep: quarter - inner),
                    .arc(center: .zero, radius: innerDiameter / 2, startAngle: b - inner, sweep: 2 * inner - pitch),
                    .arc(center: ai, radius: cornerRadius, startAngle: a + .pi + inner, sweep: quarter - inner)
                ]
                for (edge, curve) in curves.enumerated() {
                    entities.append(SketchEntity(curve, id: .derived(from: "org.maccad.spur-gear/\(id)/window/\(index)/\(edge)")))
                }
            }
            return SketchDraft(entities: entities)
        }
    }
    public var overallWidth: Double { faceWidth + (hub?.start ?? 0) + (hub?.end ?? 0) }
    public static let teethRange = 12...60
    public static let profileShiftRange = -0.5...0.5
    /// The internal tooth tips must lie above the involute base circle.
    public static let internalTeethRange = 34...60
    public static let rimThicknessRange = 0.1...1000.0
    public static let moduleRange = 0.5...5.0
    public static let faceWidthRange = 0.1...1000.0
    public static let pressureAngle: Double = 20 * .pi / 180
    public static let pressureAngleRange = (14.5 * Double.pi / 180)...(25 * Double.pi / 180)
    public static let phaseRange = (-2 * Double.pi)...(2 * Double.pi)
    public static let helixAngleRange = (-Double.pi / 4)...(Double.pi / 4)

    public static func maximumHelixAngle(pitchDiameter: Double, faceWidth: Double, herringbone: Bool = false,
                                         apexDistance: Double? = nil) -> Double {
        guard pitchDiameter.isFinite, faceWidth.isFinite, pitchDiameter > 0, faceWidth > 0 else { return 0 }
        let span = herringbone ? faceWidth / 2 : faceWidth
        if let apexDistance {
            guard apexDistance > faceWidth else { return 0 }
            let sine = pitchDiameter / (2 * hypot(apexDistance, pitchDiameter / 2))
            return min(helixAngleRange.upperBound, atan2(.pi * sine / 2, -log1p(-faceWidth / apexDistance)))
        }
        return min(helixAngleRange.upperBound, atan2(.pi * pitchDiameter, 4 * span))
    }

    public static func toothThinningRange(module: Double) -> ClosedRange<Double> {
        guard module.isFinite, module > 0 else { return 0...0 }
        return 0...(module / 4)
    }

    public let teeth: Int
    public let module: Double
    public let faceWidth: Double
    public let boreDiameter: Double
    /// Total pitch-circle arc length removed per tooth, shared equally by the two flanks.
    public let toothThinning: Double
    /// Signed rotation of the first tooth from sketch +X, in radians.
    public let phase: Double
    /// Stock outside an internal gear's root circle. Omitted for external teeth.
    public let rimThickness: Double?
    public let pressureAngleRadians: Double
    /// Signed, dimensionless rack displacement in modules. Positive shifts move the cutter outward.
    public let profileShift: Double
    /// Signed tooth inclination at the pitch cylinder, relative to the gear axis.
    /// An internal ring and its external pinion use the same sign on parallel axes.
    public let helixAngle: Double
    /// Reverse tooth inclination at mid-width with no intervening groove.
    public let herringbone: Bool
    /// Tooth count of a mating gear on a perpendicular shaft. The large end is at z=0.
    public let bevelMateTeeth: Int?
    /// Signed start count. For a worm, teeth is the pitch diameter in modules.
    public let wormStarts: Int?
    public var crossAxis: Bool { bevelMateTeeth != nil || wormStarts != nil }
    public var apexDistance: Double? { bevelMateTeeth.map { module * Double($0) / 2 } }
    public var endScale: Double { apexDistance.map { 1 - faceWidth / $0 } ?? 1 }
    public var pitchConeAngle: Double? { bevelMateTeeth.map { atan2(Double(teeth), Double($0)) } }
    public var centerTwist: Double {
        if let wormStarts { return faceWidth / (module * Double(wormStarts)) }
        if let cone = pitchConeAngle { return -tan(helixAngle) * log((1 + endScale) / 2) / sin(cone) }
        return faceWidth * tan(helixAngle) / pitchDiameter
    }
    /// Rotation in radians as the tooth advances from z = 0 to the end face.
    public var faceTwist: Double {
        if let cone = pitchConeAngle { return -tan(helixAngle) * log(endScale) / sin(cone) }
        return herringbone ? 0 : 2 * centerTwist
    }
    var spanTwist: Double { herringbone ? centerTwist : faceTwist }

    public var isInternal: Bool { rimThickness != nil }
    public var basePitch: Double { .pi * module * cos(pressureAngleRadians) }
    public var pitchDiameter: Double { module * Double(teeth) }
    public var profileShiftDistance: Double { module * profileShift }
    private var thicknessAdjustment: Double { 2 * profileShiftDistance * tan(pressureAngleRadians) - toothThinning }
    public var pitchToothThickness: Double { Double.pi * module / 2 + thicknessAdjustment }
    public var rootDiameter: Double {
        if let section = bevelSection { return 2 * section.radius(-1.25 * module) }
        return module * (Double(teeth) + (isInternal ? 2.5 : -2.5) + 2 * profileShift)
    }
    public var tipDiameter: Double {
        if let section = bevelSection { return 2 * section.radius(module) }
        return module * (Double(teeth) + (isInternal ? -2 : 2) + 2 * profileShift)
    }
    public var outsideDiameter: Double { rimThickness.map { rootDiameter + 2 * $0 } ?? tipDiameter }
    public var maximumBoreDiameter: Double { isInternal ? 0 : (hub?.diameter ?? spokes?.innerDiameter ?? rootDiameter * endScale) - 0.2 }

    public init(teeth: Int, module: Double, faceWidth: Double, boreDiameter: Double = 0,
                toothThinning: Double = 0, phase: Double = 0, rimThickness: Double? = nil,
                pressureAngleRadians: Double = Self.pressureAngle, profileShift: Double = 0,
                helixAngle: Double = 0, herringbone: Bool = false, keyway: Keyway? = nil, hub: Hub? = nil,
                spokes: Spokes? = nil, bevelMateTeeth: Int? = nil, wormStarts: Int? = nil) throws {
        self.bevelMateTeeth = bevelMateTeeth
        self.wormStarts = wormStarts
        self.keyway = keyway
        self.hub = hub
        self.spokes = spokes
        let range = rimThickness == nil ? Self.teethRange : Self.internalTeethRange
        guard range.contains(teeth) else {
            throw ModelInputError("Choose \(range.lowerBound) to \(range.upperBound) teeth.", fields: .gearTeeth)
        }
        self.teeth = teeth
        self.module = try requireInRange(module, Self.moduleRange, "Enter a module from 0.5 to 5 mm.", fields: .gearModule)
        self.faceWidth = try requireInRange(faceWidth, Self.faceWidthRange, "Enter a face width from 0.1 to 1,000 mm.", fields: .amount)
        self.boreDiameter = boreDiameter
        self.toothThinning = try requireInRange(toothThinning, Self.toothThinningRange(module: module),
                                               "Enter tooth thinning from zero to one quarter of the module.", fields: .gearThinning)
        self.phase = try requireInRange(phase, Self.phaseRange, "Enter a phase from −360° to 360°.", fields: .gearPhase)
        self.rimThickness = try rimThickness.map {
            try requireInRange($0, Self.rimThicknessRange, "Enter a rim thickness from 0.1 to 1,000 mm.", fields: .gearRim)
        }
        self.pressureAngleRadians = try requireInRange(pressureAngleRadians, Self.pressureAngleRange,
                                                      "Enter a pressure angle from 14.5° to 25°.", fields: .gearPressure)
        self.profileShift = try requireInRange(profileShift, Self.profileShiftRange,
                                              "Enter a profile shift coefficient from −0.5 to 0.5.", fields: .gearProfileShift)
        self.helixAngle = try requireInRange(helixAngle, Self.helixAngleRange,
                                            "Enter a helix angle from −45° to 45°.", fields: .gearHelix)
        self.herringbone = herringbone
        if crossAxis && (isInternal || spokes != nil || hub != nil || profileShift != 0 || herringbone) {
            throw ModelInputError("Use an external gear with no shift, hub, spokes or herringbone for a bevel gear or worm.",
                                  fields: .gearProfileShift)
        }
        if let bevelMateTeeth {
            guard Self.teethRange.contains(bevelMateTeeth), wormStarts == nil else {
                throw ModelInputError("Choose a bevel mate with 12 to 60 teeth, or switch to a worm.", fields: .gearTeeth)
            }
            guard endScale >= 0.6 else {
                throw ModelInputError("Keep axial width within 40% of the distance to the cone apex.", fields: .amount)
            }
        }
        if let wormStarts {
            guard (-4...4).contains(wormStarts), wormStarts != 0, helixAngle == 0 else {
                throw ModelInputError("Choose 1 to 4 starts and leave the helix angle at zero. The lead sets the angle.",
                                      fields: .gearHelix)
            }
            guard abs(faceTwist) <= 24 * .pi + 1e-12 else {
                throw ModelInputError("Shorten the worm to at most 12 turns or add starts.", fields: .amount)
            }
        }
        if wormStarts == nil && abs(spanTwist) > .pi / 2 + 1e-12 {
            let span = herringbone ? "twist to the center" : "total twist"
            throw ModelInputError("Reduce the helix angle or face width to keep the \(span) within 90°.",
                                  fields: .gearHelix, .amount)
        }
        if isInternal && profileShift != 0 {
            throw ModelInputError("Profile shift requires an external spur gear.", fields: .gearProfileShift)
        }
        // Shifting a full-depth rack cutter outward reduces its effective
        // addendum to (1 − x) modules. Equality is the limiting tooth.
        let sine = sin(pressureAngleRadians)
        if wormStarts == nil && !isInternal && Double(teeth) * sine * sine < 2 * (1 - profileShift) - 8 * Double.ulpOfOne {
            throw ModelInputError("Increase profile shift, increase the pressure angle or add teeth to avoid undercutting the tooth roots.",
                                  fields: profileShift == 0 ? [.gearPressure, .gearTeeth] : [.gearProfileShift, .gearPressure, .gearTeeth])
        }
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        if let bevel = bevelSection {
            guard bevel.halfAngle(module) * tipDiameter >= minimum,
                  (Double.pi / Double(teeth) - bevel.halfAngle(-1.25 * module)) * rootDiameter >= minimum else {
                throw ModelInputError("Adjust the pressure angle or thinning to give the bevel teeth a tip and root gap.",
                                      fields: .gearPressure, .gearThinning)
            }
        } else if wormStarts == nil {
            try validateInvolute(minimum: minimum)
        }
        if let spokes {
            guard !isInternal else {
                throw ModelInputError("Spokes require an external gear.", fields: .gearSpokeCount)
            }
            guard spokes.outerDiameter <= rootDiameter - 0.2 else {
                throw ModelInputError("Leave 0.1 mm between the windows and the tooth roots.", fields: .gearSpokeOuter)
            }
            if let hub, hub.diameter > spokes.innerDiameter - 0.2 {
                throw ModelInputError("Leave 0.1 mm between the hub and the windows.", fields: .gearHubDiameter, .gearSpokeInner)
            }
            guard boreDiameter <= spokes.innerDiameter - 0.2 else {
                throw ModelInputError("Leave 0.1 mm between the bore and the windows.", fields: .gearBore, .gearSpokeInner)
            }
        }
        if let hub {
            guard !isInternal else {
                throw ModelInputError("A hub needs an external gear.", fields: .gearHubDiameter)
            }
            guard hub.diameter >= 0.2, hub.diameter <= rootDiameter - 0.2 else {
                throw ModelInputError("Use a hub diameter of at least 0.2 mm and leave 0.1 mm below the tooth roots.",
                                      fields: .gearHubDiameter)
            }
            for (length, field) in [(hub.start, ModelInputError.Field.gearHubStart), (hub.end, .gearHubEnd)] {
                guard length == 0 || Self.faceWidthRange.contains(length) else {
                    throw ModelInputError("Use zero or a hub extension from 0.1 to 1,000 mm.", fields: field)
                }
            }
            guard hub.start > 0 || hub.end > 0 else {
                throw ModelInputError("Extend the hub on at least one face.", fields: .gearHubStart, .gearHubEnd)
            }
            guard boreDiameter <= maximumBoreDiameter else {
                throw ModelInputError("Leave at least 0.1 mm of hub wall around the bore.", fields: .gearHubDiameter, .gearBore)
            }
        }
        if let keyway {
            guard !isInternal, boreDiameter > 0 else {
                throw ModelInputError("A keyway needs an external gear with a bore.", fields: .gearBore)
            }
            guard keyway.width >= minimum, keyway.width <= boreDiameter - minimum else {
                throw ModelInputError("Use a keyway width of at least 0.001 mm and at least 0.001 mm narrower than the bore.",
                                      fields: .gearKeyWidth, .gearBore)
            }
            guard keyway.depth >= minimum else {
                throw ModelInputError("Enter a keyway depth of at least 0.001 mm.", fields: .gearKeyDepth)
            }
            guard Self.phaseRange.contains(keyway.angle) else {
                throw ModelInputError("Enter a keyway angle from −360° to 360°.", fields: .gearKeyAngle)
            }
            guard hypot(boreDiameter / 2 + keyway.depth, keyway.width / 2) <= maximumBoreDiameter / 2 else {
                if hub != nil {
                    throw ModelInputError("Leave 0.1 mm between the keyway corners and the outside of the hub.",
                                          fields: .gearHubDiameter, .gearKeyDepth, .gearKeyWidth, .gearBore)
                }
                if spokes != nil {
                    throw ModelInputError("Leave 0.1 mm between the keyway corners and the windows.",
                                          fields: .gearSpokeInner, .gearKeyDepth, .gearKeyWidth, .gearBore)
                }
                throw ModelInputError("Leave 0.1 mm between the keyway corners and the tooth roots.",
                                      fields: .gearKeyDepth, .gearKeyWidth, .gearBore)
            }
        }
        if isInternal {
            guard boreDiameter == 0 else {
                throw ModelInputError("Set the bore to zero for an internally toothed ring.", fields: .gearBore)
            }
            return
        }
        guard boreDiameter == 0 || Curve.supportedRadiusRange.contains(boreDiameter / 2) else {
            throw ModelInputError("Enter a bore diameter of at least 0.002 mm, or zero for a solid gear.", fields: .gearBore)
        }
        guard boreDiameter <= maximumBoreDiameter else {
            throw ModelInputError("Leave at least 0.1 mm of material between the bore and the tooth roots.", fields: .gearBore)
        }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["teeth", "module", "faceWidth", "boreDiameter",
                                                           "toothThinning", "phase", "rimThickness", "pressureAngleRadians", "profileShift",
                                                           "helixAngle", "herringbone", "keyway", "hub", "spokes", "bevelMateTeeth", "wormStarts"])
        try self.init(teeth: object.get("teeth"), module: object.get("module"),
                      faceWidth: object.get("faceWidth"), boreDiameter: object.get("boreDiameter"),
                      toothThinning: object.getPresent("toothThinning") ?? 0, phase: object.getPresent("phase") ?? 0,
                      rimThickness: object.getPresent("rimThickness"),
                      pressureAngleRadians: object.getPresent("pressureAngleRadians") ?? Self.pressureAngle,
                      profileShift: object.getPresent("profileShift") ?? 0, helixAngle: object.getPresent("helixAngle") ?? 0,
                      herringbone: object.getPresent("herringbone") ?? false, keyway: object.getPresent("keyway"),
                      hub: object.getPresent("hub"), spokes: object.getPresent("spokes"),
                      bevelMateTeeth: object.getPresent("bevelMateTeeth"), wormStarts: object.getPresent("wormStarts"))
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(teeth, forKey: "teeth")
        try object.encode(module, forKey: "module")
        try object.encode(faceWidth, forKey: "faceWidth")
        try object.encode(boreDiameter, forKey: "boreDiameter")
        try object.encodeIfPresent(keyway, forKey: "keyway")
        try object.encodeIfPresent(hub, forKey: "hub")
        try object.encodeIfPresent(bevelMateTeeth, forKey: "bevelMateTeeth")
        try object.encodeIfPresent(wormStarts, forKey: "wormStarts")
        try object.encodeIfPresent(spokes, forKey: "spokes")
        if toothThinning != 0 { try object.encode(toothThinning, forKey: "toothThinning") }
        if phase != 0 { try object.encode(phase, forKey: "phase") }
        try object.encodeIfPresent(rimThickness, forKey: "rimThickness")
        if pressureAngleRadians != Self.pressureAngle { try object.encode(pressureAngleRadians, forKey: "pressureAngleRadians") }
        if profileShift != 0 { try object.encode(profileShift, forKey: "profileShift") }
        if helixAngle != 0 { try object.encode(helixAngle, forKey: "helixAngle") }
        if herringbone { try object.encode(true, forKey: "herringbone") }
    }

    private func validateInvolute(minimum: Double) throws {
        let section = toothSection
        if isInternal && section.low <= section.base {
            throw ModelInputError("Increase the pressure angle or add teeth to keep the ring tips above the base circle.",
                                  fields: .gearPressure, .gearTeeth)
        }
        if section.base > section.low && section.base - section.low < minimum {
            throw ModelInputError("Adjust the pressure angle or tooth count to avoid a root extension shorter than 0.001 mm.",
                                  fields: profileShift == 0 ? [.gearPressure, .gearTeeth] : [.gearProfileShift, .gearPressure, .gearTeeth])
        }
        guard section.high * 2 * section.halfHigh >= minimum &&
              section.low * (section.pitch - 2 * section.halfLow) >= minimum else {
            throw ModelInputError("Adjust the pressure angle or thinning to leave at least 0.001 mm at each tooth tip and root.",
                                  fields: profileShift == 0 ? [.gearPressure, .gearThinning] : [.gearProfileShift, .gearPressure, .gearThinning])
        }
    }

    private struct ToothSection {
        let pitch, low, high, base, first, middle, last, halfBase, halfLow, halfHigh: Double
    }

    private var toothSection: ToothSection {
        let pitch = 2 * Double.pi / Double(teeth)
        let low = (isInternal ? tipDiameter : rootDiameter) / 2
        let high = (isInternal ? rootDiameter : tipDiameter) / 2
        let nominalBase = pitchDiameter / 2 * cos(pressureAngleRadians)
        // A root exactly on the base circle must not grow a microscopic edge
        // when the angle has made a round trip through degrees.
        let base = abs(nominalBase - low) <= 8 * nominalBase.ulp ? low : nominalBase
        func roll(at radius: Double) -> Double {
            sqrt(max(0, (radius - base) * (radius + base))) / base
        }
        let first = roll(at: low), middle = tan(pressureAngleRadians), last = roll(at: high)
        // Thinning widens an internal space and narrows an external tooth.
        // Both pitch points remain exact interpolation knots.
        let adjustment = (isInternal ? toothThinning : thicknessAdjustment) / pitchDiameter
        let halfBase = pitch / 4 + adjustment + middle - pressureAngleRadians
        let halfLow = halfBase - (first - atan(first))
        let halfHigh = halfBase - (last - atan(last))
        return ToothSection(pitch: pitch, low: low, high: high, base: base, first: first, middle: middle, last: last,
                            halfBase: halfBase, halfLow: halfLow, halfHigh: halfHigh)
    }

    /// Walk a counterclockwise involute outline. For a ring this loop cuts the
    /// opening, so the first space is half a pitch past the first tooth.
    func profile(id: CADID) throws -> SketchDraft {
        if let bevel = bevelSection { return try bevel.profile(id: id, gear: self) }
        if let wormStarts { return wormProfile(id: id, starts: abs(wormStarts)) }
        let section = toothSection
        let pitch = section.pitch, low = section.low, high = section.high, base = section.base
        let first = section.first, middle = section.middle, last = section.last
        let halfBase = section.halfBase, halfLow = section.halfLow, halfHigh = section.halfHigh
        let rotation = phase.remainder(dividingBy: 2 * .pi) + (isInternal ? pitch / 2 : 0)
        // Steep pressure angles may need a third span below pitch. A small
        // shifted pinion may need one above it too. Decide at maximum module
        // so resizing preserves edge identities at the root, pitch and tip.
        func needsThirdSpan(_ a: Double, _ b: Double) -> Bool {
            let bound = base * Self.moduleRange.upperBound / module * sqrt(9 + b * b)
                * pow((b - a) / 2, 4) / 384
            return bound + InvoluteSpan.minimumHandle * 4 / 9 >= 0.001
        }
        let split = needsThirdSpan(first, middle)
        var knots = split ? [first, first + (middle - first) / 3, middle - (middle - first) / 3] : [first, (first + middle) / 2]
        var roles = split ? ["0", "transition", "1"] : ["0", "1"]
        if needsThirdSpan(middle, last) {
            knots += [middle, middle + (last - middle) / 3, last - (last - middle) / 3, last]
            roles += ["2", "tipTransition", "3"]
        } else {
            knots += [middle, (middle + last) / 2, last]
            roles += ["2", "3"]
        }
        let flank = zip(knots, knots.dropFirst()).map { InvoluteSpan(base: base, from: $0, to: $1) }

        var entities: [SketchEntity] = []
        entities.reserveCapacity(teeth * (flank.count * 2 + (low < base ? 4 : 2)) + 1)
        let prefix = "org.maccad.spur-gear/\(id)/" + (isInternal ? "ring/" : "")
        func add(_ curve: Curve, _ role: String) {
            entities.append(SketchEntity(curve, id: .derived(from: prefix + role)))
        }
        for tooth in 0..<teeth {
            try Task.checkCancellation()
            let center = Double(tooth) * pitch + rotation
            let lower = Point2(cos(center - halfBase), sin(center - halfBase))
            let upper = Point2(cos(center + halfBase), sin(center + halfBase))
            // Name the ring's flanks by the tooth they bound, including the
            // last space's far flank on tooth zero when the tooth count changes.
            let next = (tooth + 1) % teeth
            let lowerKey = isInternal ? "\(tooth)/upper" : "\(tooth)/lower"
            let upperKey = isInternal ? "\(next)/lower" : "\(tooth)/upper"
            if low < base { add(.line(low * lower, base * lower), "\(lowerKey)/root") }
            for i in flank.indices {
                add(flank[i].curve(direction: lower, mirrored: false), "\(lowerKey)/\(roles[i])")
            }
            add(.arc(center: .zero, radius: high, startAngle: center - halfHigh, sweep: 2 * halfHigh),
                isInternal ? "\(tooth)/root" : "\(tooth)/tip")
            for i in flank.indices.reversed() {
                add(flank[i].curve(direction: upper, mirrored: true), "\(upperKey)/\(roles[i])")
            }
            if low < base { add(.line(base * upper, low * upper), "\(upperKey)/root") }
            add(.arc(center: .zero, radius: low, startAngle: center + halfLow, sweep: pitch - 2 * halfLow),
                isInternal ? "\(next)/tip" : "\(tooth)/root")
        }
        if isInternal { add(.circle(center: .zero, radius: outsideDiameter / 2), "outside") }
        if boreDiameter > 0 { add(.circle(center: .zero, radius: boreDiameter / 2), "bore") }
        return SketchDraft(entities: entities)
    }
}

/// Cubic Hermite interpolation of the involute in roll angle t. With base
/// radius B the fourth derivative has norm B√(9+t²), bounding the error on
/// each interval by B√(9+tMax²) Δt⁴ / 384. Including the base handle below,
/// the bound stays below 0.001 mm over the supported tooth and module ranges.
private struct InvoluteSpan {
    static let minimumHandle = 0.0002
    let start, control1, control2, end: Point2

    init(base: Double, from a: Double, to b: Double) {
        func point(_ t: Double) -> Point2 {
            base * Point2(cos(t) + t * sin(t), sin(t) - t * cos(t))
        }
        let scale = base * (b - a) / 3
        start = point(a)
        end = point(b)
        // At the base circle the derivative vanishes. Keep a measurable
        // tangent handle even just above it, moving the curve by at most 4δ/9.
        control1 = start + max(Self.minimumHandle, a * scale) * Point2(cos(a), sin(a))
        control2 = end - (b * scale) * Point2(cos(b), sin(b))
    }

    func curve(direction: Point2, mirrored: Bool) -> Curve {
        let tangent = mirrored ? Point2(direction.y, -direction.x) : Point2(-direction.y, direction.x)
        func place(_ p: Point2) -> Point2 { p.x * direction + p.y * tangent }
        if mirrored {
            return .spline(start: place(end), control1: place(control2), control2: place(control1), end: place(start))
        }
        return .spline(start: place(start), control1: place(control1), control2: place(control2), end: place(end))
    }
}
