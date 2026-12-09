import Foundation
import MacCadSketch

public struct ModelInputError: LocalizedError, Equatable, Sendable {
    public enum Field: Hashable, Sendable {
        case profile, axis, target, tool, edges, support, amount
        case centerX, centerY, diameter, blindDepth, entranceDiameter, entranceDepth, entranceAngle
        case columns, rows, columnSpacing, rowSpacing, instances, patternCenterX, patternCenterY, sweep
        case rotation(Int), translation(Int)
    }

    public let message: String
    public let fields: [Field]
    public let subshapeKey: String?
    public var errorDescription: String? { message }

    public init(_ message: String, fields: Field...) {
        self.init(message, fields: fields)
    }

    public init(_ message: String, fields: [Field], subshapeKey: String? = nil) {
        self.message = message
        self.fields = fields
        self.subshapeKey = subshapeKey
    }
}

public enum Dimensions {
    private static let directionMarks = CharacterSet(charactersIn: "\u{061C}\u{200E}\u{200F}")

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
        formatEditable(millimeters / unit.multiplier, locale: locale)
    }

    public static func formatAngle(_ radians: Double, locale: Locale = .current) -> String {
        formatEditable(radians / .pi * 180, locale: locale)
    }

    private static func formatEditable(_ value: Double, locale: Locale) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...6)).grouping(.never).locale(locale)
        if value.sign == .minus, abs(value) < 0.000001 {
            let zero = 0.0.formatted(style)
            if (-value).formatted(style) == zero { return zero }
        }
        return value.formatted(style)
    }

    public static func formatMeasurement(_ value: Double, fractionDigits: Int, grouped: Bool = true,
                                         locale: Locale = .current) -> String {
        let style = FloatingPointFormatStyle<Double>.number.locale(locale).grouping(grouped ? .automatic : .never)
        if value != 0, abs(value) < pow(10, -Double(fractionDigits)) {
            return value.formatted(style.notation(.scientific).precision(.significantDigits(1...4)))
        }
        return (value == 0 ? 0.0 : value).formatted(style.precision(.fractionLength(0...fractionDigits)))
    }

    public static func integer(_ text: String) -> Int? {
        Int(normalizedNumber(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private static func normalizedNumber(_ text: String) -> String {
        let stripped = text.trimmingCharacters(in: directionMarks)
        if stripped.utf8.allSatisfy({ $0 < 128 }) { return stripped }
        return stripped.unicodeScalars.reduce(into: "") { result, scalar in
            if scalar == "\u{2212}" { result.append("-") }
            else if scalar.properties.numericType == .decimal, let value = Character(scalar).wholeNumberValue {
                result.append(String(value))
            } else { result.unicodeScalars.append(scalar) }
        }
    }

    private static func number(_ text: String, suffixes: [String], locale: Locale) throws -> (Double, String) {
        let decimal = locale.decimalSeparator ?? "."
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = suffixes.sorted { $0.count > $1.count }.first { token.hasSuffix($0) } ?? ""
        let numeric = normalizedNumber(String(token.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces))
        let separator = NSRegularExpression.escapedPattern(for: decimal)
        let pattern = "^[+-]?(?:[0-9]+(?:\(separator)[0-9]+)?|\(separator)[0-9]+)$"
        guard numeric.range(of: pattern, options: .regularExpression) != nil,
              let value = Double(numeric.replacingOccurrences(of: decimal, with: ".")), value.isFinite else {
            throw SketchError.invalid("Enter a number with an optional unit suffix.")
        }
        return (value, suffix)
    }
}
