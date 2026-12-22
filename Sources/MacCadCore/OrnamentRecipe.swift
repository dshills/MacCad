import Foundation
import MacCadSketch

/// MOD-79. The sketch stores both its generated geometry and the editor settings.
/// A datum sketch can make a blank. A face sketch uses the selected stock instead.
public struct OrnamentRecipe: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case rosette, guilloche, relief, lace, knurl
    }
    public var kind: Kind
    public var lobes = 12
    public var rows = 3
    public var phaseDegrees = 0.0
    public var radiusMM = 30.0
    public var innerMM = 6.0
    public var amplitudeMM = 2.0
    public var fillPercent = 60.0
    public var thicknessMM = 3.0
    public var depthMM = 0.45
    public var plane = DatumPlane.xy
    public var offsetMM = 0.0
    public var xMM = 0.0
    public var yMM = 0.0

    public init(kind: Kind = .rosette) { self.kind = kind }

    public func validate() throws {
        guard (3...48).contains(lobes), (1...10).contains(rows),
              (10...90).contains(fillPercent), abs(phaseDegrees) <= 360,
              (1...500).contains(radiusMM), (0...500).contains(innerMM),
              (0...500).contains(amplitudeMM), (0.01...1000).contains(thicknessMM),
              (0.001...1000).contains(depthMM), abs(offsetMM) <= 100_000,
              abs(xMM) <= 99_000, abs(yMM) <= 99_000 else {
            throw SketchError.invalid("Use 3–48 lobes, 1–10 rows, 10–90% fill and valid radii and depths.")
        }
        guard radiusMM - innerMM >= 0.1, innerMM == 0 || innerMM >= 0.01 else {
            throw SketchError.invalid("Keep at least 0.1 mm between the inner and outer radii.")
        }
    }
}
