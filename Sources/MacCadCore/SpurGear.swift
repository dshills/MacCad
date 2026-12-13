import Foundation
import MacCadSketch

/// Unshifted spur gear with a 20° pressure angle and full-depth teeth.
/// External flanks below the base circle continue radially to a sharp root.
public struct SpurGearParameters: Codable, Equatable, Sendable {
    public static let teethRange = 18...60
    /// The internal tooth tips must lie above the involute base circle.
    public static let internalTeethRange = 34...60
    public static let rimThicknessRange = 0.1...1000.0
    public static let moduleRange = 0.5...5.0
    public static let faceWidthRange = 0.1...1000.0
    public static let pressureAngle: Double = 20 * .pi / 180
    public static let phaseRange = (-2 * Double.pi)...(2 * Double.pi)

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

    public var isInternal: Bool { rimThickness != nil }
    public var pitchDiameter: Double { module * Double(teeth) }
    public var pitchToothThickness: Double { Double.pi * module / 2 - toothThinning }
    public var rootDiameter: Double { module * (Double(teeth) + (isInternal ? 2.5 : -2.5)) }
    public var tipDiameter: Double { module * (Double(teeth) + (isInternal ? -2 : 2)) }
    public var outsideDiameter: Double { rimThickness.map { rootDiameter + 2 * $0 } ?? tipDiameter }
    public var maximumBoreDiameter: Double { isInternal ? 0 : rootDiameter - 0.2 }

    public init(teeth: Int, module: Double, faceWidth: Double, boreDiameter: Double = 0,
                toothThinning: Double = 0, phase: Double = 0, rimThickness: Double? = nil) throws {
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
        let object = try decoder.wireContainer(requiring: ["teeth", "module", "faceWidth", "boreDiameter", "toothThinning", "phase", "rimThickness"])
        try self.init(teeth: object.get("teeth"), module: object.get("module"),
                      faceWidth: object.get("faceWidth"), boreDiameter: object.get("boreDiameter"),
                      toothThinning: object.getPresent("toothThinning") ?? 0, phase: object.getPresent("phase") ?? 0,
                      rimThickness: object.getPresent("rimThickness"))
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(teeth, forKey: "teeth")
        try object.encode(module, forKey: "module")
        try object.encode(faceWidth, forKey: "faceWidth")
        try object.encode(boreDiameter, forKey: "boreDiameter")
        if toothThinning != 0 { try object.encode(toothThinning, forKey: "toothThinning") }
        if phase != 0 { try object.encode(phase, forKey: "phase") }
        try object.encodeIfPresent(rimThickness, forKey: "rimThickness")
    }

    /// Walk a counterclockwise involute outline. For a ring this loop cuts the
    /// opening, so the first space is half a pitch past the first tooth.
    func profile(id: CADID) throws -> SketchDraft {
        let pitch = 2 * Double.pi / Double(teeth)
        let rotation = phase.remainder(dividingBy: 2 * .pi) + (isInternal ? pitch / 2 : 0)
        let low = (isInternal ? tipDiameter : rootDiameter) / 2
        let high = (isInternal ? rootDiameter : tipDiameter) / 2
        let base = pitchDiameter / 2 * cos(Self.pressureAngle)
        func roll(at radius: Double) -> Double {
            sqrt(max(0, (radius - base) * (radius + base))) / base
        }
        let first = roll(at: low), middle = tan(Self.pressureAngle), last = roll(at: high)
        // Thinning widens an internal space and narrows an external tooth.
        // Both pitch points remain exact interpolation knots.
        let adjustment = (isInternal ? toothThinning : -toothThinning) / pitchDiameter
        let halfBase = pitch / 4 + adjustment + middle - Self.pressureAngle
        let halfLow = halfBase - (first - atan(first))
        let halfHigh = halfBase - (last - atan(last))
        let knots = [first, (first + middle) / 2, middle, (middle + last) / 2, last]
        let flank = zip(knots, knots.dropFirst()).map { InvoluteSpan(base: base, from: $0, to: $1) }

        var entities: [SketchEntity] = []
        entities.reserveCapacity(teeth * (low < base ? 12 : 10) + 1)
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
                add(flank[i].curve(direction: lower, mirrored: false), "\(lowerKey)/\(i)")
            }
            add(.arc(center: .zero, radius: high, startAngle: center - halfHigh, sweep: 2 * halfHigh),
                isInternal ? "\(tooth)/root" : "\(tooth)/tip")
            for i in flank.indices.reversed() {
                add(flank[i].curve(direction: upper, mirrored: true), "\(upperKey)/\(i)")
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
    let start, control1, control2, end: Point2

    init(base: Double, from a: Double, to b: Double) {
        func point(_ t: Double) -> Point2 {
            base * Point2(cos(t) + t * sin(t), sin(t) - t * cos(t))
        }
        let scale = base * (b - a) / 3
        start = point(a)
        end = point(b)
        // At t=0 the derivative vanishes. A short radial handle preserves
        // tangency to the root extension and moves the curve by at most 4δ/9.
        control1 = start + (a == 0 ? 0.0002 : a * scale) * Point2(cos(a), sin(a))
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
