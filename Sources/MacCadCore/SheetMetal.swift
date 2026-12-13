import Foundation
import MacCadSketch

/// A constant-width strip. Straight runs are measured between tangent points.
/// Positive bends turn from +X toward +Z. Width lies along +Y.
public struct SheetMetalParameters: Equatable, Codable, Sendable {
    public static let maxBends = 16
    public let width, thickness, insideRadius, kFactor: Double
    public let runs: [Double]
    public let bendDegrees: [Double]
    public let flat: Bool

    public init(width: Double, thickness: Double, insideRadius: Double, kFactor: Double,
                runs: [Double], bendDegrees: [Double], flat: Bool = false) throws {
        guard (0.01...100_000).contains(width), (0.01...1000).contains(thickness),
              (0.01...10_000).contains(insideRadius) else {
            throw ModelInputError("Enter a positive sheet width, thickness and inside radius of at least 0.01 mm.", fields: .amount)
        }
        guard (0...1).contains(kFactor) else {
            throw ModelInputError("Enter a K-factor from 0 to 1.", fields: .amount)
        }
        guard bendDegrees.count <= Self.maxBends, runs.count == bendDegrees.count + 1,
              runs.allSatisfy({ (0.01...100_000).contains($0) }) else {
            throw ModelInputError("Use one more straight run than bends, each at least 0.01 mm, with up to 16 bends.", fields: .profile)
        }
        guard bendDegrees.allSatisfy({ (1...179).contains(abs($0)) }) else {
            throw ModelInputError("Bend angles must be 1° to 179° in either direction.", fields: .profile)
        }
        self.width = width
        self.thickness = thickness
        self.insideRadius = insideRadius
        self.kFactor = kFactor
        self.runs = runs
        self.bendDegrees = bendDegrees
        self.flat = flat
        guard flatLength <= 100_000 else {
            throw ModelInputError("Keep the developed length within 100,000 mm.", fields: .profile)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.wireContainer(requiring: ["width", "thickness", "insideRadius", "kFactor", "runs", "bendDegrees", "flat"])
        try self.init(width: c.get("width"), thickness: c.get("thickness"), insideRadius: c.get("insideRadius"),
                      kFactor: c.get("kFactor"), runs: c.get("runs"), bendDegrees: c.get("bendDegrees"), flat: c.get("flat"))
    }

    public var allowances: [Double] {
        bendDegrees.map { abs($0) * .pi / 180 * (insideRadius + kFactor * thickness) }
    }
    public var flatLength: Double { runs.reduce(0, +) + allowances.reduce(0, +) }
    /// Positions follow the developed blank from the leading edge of the first run.
    public struct BendStation: Sendable, Equatable {
        public let number: Int
        public let degrees, allowance, start, end: Double
        public var center: Double { end - allowance / 2 }
        public var direction: String { degrees > 0 ? "Up" : "Down" }
    }

    public var bendStations: [BendStation] {
        var x = 0.0
        return allowances.enumerated().map { i, allowance in
            let start = x + runs[i]
            x += runs[i] + allowance
            return BendStation(number: i + 1, degrees: bendDegrees[i], allowance: allowance, start: start, end: x)
        }
    }
    public var bendCenters: [Double] { bendStations.map(\.center) }

    public func bendCSV() -> Data {
        let header = "Bend,Direction,Angle_deg,Start_mm,Center_mm,End_mm,Allowance_mm,InsideRadius_mm,Thickness_mm,KFactor,FlatLength_mm,Width_mm"
        let locale = Locale(identifier: "en_US_POSIX")
        let length = flatLength
        let rows = bendStations.map { bend in
            let values = [bend.degrees, bend.start, bend.center, bend.end, bend.allowance,
                          insideRadius, thickness, kFactor, length, width]
            return ([String(bend.number), bend.direction] + values.map { String(format: "%.9f", locale: locale, $0) })
                .joined(separator: ",")
        }
        return Data((([header] + rows).joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// Construct both skins of a tangent line/arc chain. Neutral-axis allowance
    /// affects the blank only; the formed radii are independent of K.
    func profile(id: CADID) -> SketchDraft {
        var curves: [SketchEntity] = []
        func add(_ curve: Curve, _ label: String) {
            let state = flat ? "flat" : "folded"
            curves.append(SketchEntity(curve, id: .derived(from: "sheet/\(id)/\(state)/\(label)")))
        }
        let lengths = flat ? [flatLength] : runs
        let turns = flat ? [] : bendDegrees
        var heading = 0.0
        var foot = Point2.zero
        var top = Point2(0, thickness)
        add(.line(top, foot), "start")
        for (i, length) in lengths.enumerated() {
            let delta = Point2(cos(heading), sin(heading)) * length
            add(.line(foot, foot + delta), "a/\(i)")
            add(.line(top + delta, top), "b/\(i)")
            foot += delta
            top += delta
            guard i < turns.count else { break }
            let angle = turns[i] * .pi / 180
            let start = heading + (angle > 0 ? -Double.pi / 2 : Double.pi / 2)
            let a = insideRadius + (angle > 0 ? thickness : 0)
            let b = insideRadius + (angle > 0 ? 0 : thickness)
            let center = foot - Point2(cos(start), sin(start)) * a
            add(.arc(center: center, radius: a, startAngle: start, sweep: angle), "outerA/\(i)")
            add(.arc(center: center, radius: b, startAngle: start + angle, sweep: -angle), "outerB/\(i)")
            let radial = Point2(cos(start + angle), sin(start + angle))
            foot = center + radial * a
            top = center + radial * b
            heading += angle
        }
        add(.line(foot, top), "end")
        return SketchDraft(entities: curves)
    }

    public func flatDXF(includeBends: Bool) throws -> Data {
        let corners = [Point2.zero, Point2(flatLength, 0), Point2(flatLength, width), Point2(0, width)]
        var curves = corners.indices.map { Curve.line(corners[$0], corners[($0 + 1) % 4]) }
        var layers = Array(repeating: SketchDXF.Layer.cut, count: 4)
        if includeBends {
            for (x, degrees) in zip(bendCenters, bendDegrees) {
                curves.append(.line(Point2(x, 0), Point2(x, width)))
                layers.append(degrees > 0 ? .up : .down)
            }
        }
        return try SketchDXF.encode(curves, unit: .mm, layers: layers)
    }
}
