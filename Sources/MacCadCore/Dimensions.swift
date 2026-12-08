import Foundation
import MacCadSketch

public enum Dimensions {
    public static func length(_ text: String, unit: LengthUnit, locale: Locale = .current) throws -> Double {
        let (value, suffix) = try number(text, suffixes: LengthUnit.allCases.map(\.rawValue), locale: locale)
        let result = value * (LengthUnit(rawValue: suffix) ?? unit).multiplier
        guard result.isFinite else { throw SketchError.invalid("Enter a finite length.") }
        return result
    }

    public static func angle(_ text: String, locale: Locale = .current) throws -> Double {
        let (value, suffix) = try number(text, suffixes: ["deg", "rad"], locale: locale)
        return suffix == "rad" ? value : value / 180 * .pi
    }

    public static func format(_ millimeters: Double, unit: LengthUnit, locale: Locale = .current) -> String {
        (millimeters / unit.multiplier).formatted(.number.precision(.fractionLength(0...6)).grouping(.never).locale(locale))
    }

    private static func number(_ text: String, suffixes: [String], locale: Locale) throws -> (Double, String) {
        let decimal = locale.decimalSeparator ?? "."
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = suffixes.sorted { $0.count > $1.count }.first { token.hasSuffix($0) } ?? ""
        let numeric = String(token.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        let separator = NSRegularExpression.escapedPattern(for: decimal)
        let pattern = "^[+-]?(?:[0-9]+(?:\(separator)[0-9]+)?|\(separator)[0-9]+)$"
        guard numeric.range(of: pattern, options: .regularExpression) != nil,
              let value = Double(numeric.replacingOccurrences(of: decimal, with: ".")), value.isFinite else {
            throw SketchError.invalid("Enter a number with an optional unit suffix.")
        }
        return (value, suffix)
    }
}
