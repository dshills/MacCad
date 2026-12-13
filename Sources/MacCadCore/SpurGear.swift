import Foundation
import MacCadSketch

/// External, unshifted spur gear with a 20° pressure angle and full-depth teeth.
/// Below the base circle the flanks continue radially to a sharp root.
public struct SpurGearParameters: Codable, Equatable, Sendable {
    public static let teethRange = 18...60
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

    public var pitchDiameter: Double { module * Double(teeth) }
    public var pitchToothThickness: Double { Double.pi * module / 2 - toothThinning }
    public var rootDiameter: Double { module * (Double(teeth) - 2.5) }
    public var outsideDiameter: Double { module * (Double(teeth) + 2) }
    public var maximumBoreDiameter: Double { rootDiameter - 0.2 }

    public init(teeth: Int, module: Double, faceWidth: Double, boreDiameter: Double = 0,
                toothThinning: Double = 0, phase: Double = 0) throws {
        guard Self.teethRange.contains(teeth) else {
            throw ModelInputError("Choose 18 to 60 teeth.", fields: .gearTeeth)
        }
        self.teeth = teeth
        self.module = try requireInRange(module, Self.moduleRange, "Enter a module from 0.5 to 5 mm.", fields: .gearModule)
        self.faceWidth = try requireInRange(faceWidth, Self.faceWidthRange, "Enter a face width from 0.1 to 1,000 mm.", fields: .amount)
        self.boreDiameter = boreDiameter
        self.toothThinning = try requireInRange(toothThinning, Self.toothThinningRange(module: module),
                                               "Enter tooth thinning from zero to one quarter of the module.", fields: .gearThinning)
        self.phase = try requireInRange(phase, Self.phaseRange, "Enter a phase from −360° to 360°.", fields: .gearPhase)
        guard boreDiameter == 0 || Curve.supportedRadiusRange.contains(boreDiameter / 2) else {
            throw ModelInputError("Enter a bore diameter of at least 0.002 mm, or zero for a solid gear.", fields: .gearBore)
        }
        guard boreDiameter <= maximumBoreDiameter else {
            throw ModelInputError("Leave at least 0.1 mm of material between the bore and the tooth roots.", fields: .gearBore)
        }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["teeth", "module", "faceWidth", "boreDiameter", "toothThinning", "phase"])
        try self.init(teeth: object.get("teeth"), module: object.get("module"),
                      faceWidth: object.get("faceWidth"), boreDiameter: object.get("boreDiameter"),
                      toothThinning: object.getPresent("toothThinning") ?? 0, phase: object.getPresent("phase") ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(teeth, forKey: "teeth")
        try object.encode(module, forKey: "module")
        try object.encode(faceWidth, forKey: "faceWidth")
        try object.encode(boreDiameter, forKey: "boreDiameter")
        if toothThinning != 0 { try object.encode(toothThinning, forKey: "toothThinning") }
        if phase != 0 { try object.encode(phase, forKey: "phase") }
    }

    /// Walk the tooth tips counterclockwise, starting with the tooth centered at the phase angle.
    func profile(id: CADID) throws -> SketchDraft {
        let pitch = 2 * Double.pi / Double(teeth)
        let rotation = phase.remainder(dividingBy: 2 * .pi)
        let root = rootDiameter / 2, tip = outsideDiameter / 2
        let base = pitchDiameter / 2 * cos(Self.pressureAngle)
        func roll(at radius: Double) -> Double {
            sqrt(max(0, (radius - base) * (radius + base))) / base
        }
        let first = roll(at: root), middle = tan(Self.pressureAngle), last = roll(at: tip)
        // Rotate each flank by half the pitch-circle thinning divided by the
        // pitch radius. The pitch points are exact interpolation knots.
        let halfBase = pitch / 4 - toothThinning / pitchDiameter + middle - Self.pressureAngle
        let halfRoot = halfBase - (first - atan(first))
        let halfTip = halfBase - (last - atan(last))
        let knots = [first, (first + middle) / 2, middle, (middle + last) / 2, last]
        let flank = zip(knots, knots.dropFirst()).map { InvoluteSpan(base: base, from: $0, to: $1) }

        var entities: [SketchEntity] = []
        entities.reserveCapacity(teeth * (root < base ? 12 : 10) + 1)
        func add(_ curve: Curve, _ role: String) {
            entities.append(SketchEntity(curve, id: .derived(from: "org.maccad.spur-gear/\(id)/\(role)")))
        }
        for tooth in 0..<teeth {
            try Task.checkCancellation()
            let center = Double(tooth) * pitch + rotation
            let lower = Point2(cos(center - halfBase), sin(center - halfBase))
            let upper = Point2(cos(center + halfBase), sin(center + halfBase))
            if root < base { add(.line(root * lower, base * lower), "\(tooth)/lower/root") }
            for i in flank.indices {
                add(flank[i].curve(direction: lower, mirrored: false), "\(tooth)/lower/\(i)")
            }
            add(.arc(center: .zero, radius: tip, startAngle: center - halfTip, sweep: 2 * halfTip), "\(tooth)/tip")
            for i in flank.indices.reversed() {
                add(flank[i].curve(direction: upper, mirrored: true), "\(tooth)/upper/\(i)")
            }
            if root < base { add(.line(base * upper, root * upper), "\(tooth)/upper/root") }
            add(.arc(center: .zero, radius: root, startAngle: center + halfRoot, sweep: pitch - 2 * halfRoot), "\(tooth)/root")
        }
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
