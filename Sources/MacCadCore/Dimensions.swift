import Foundation
import MacCadSketch

public struct ModelInputError: LocalizedError, Equatable, Sendable {
    public enum Field: Hashable, Codable, Sendable {
        case profile, path, axis, target, tool, edges, faces, vertices, support, endFace, amount, planeOffset, planeAngle, pathAngle, pathDistance, pathEndPitch
        case centerX, centerY, diameter, blindDepth, drillPointAngle, entranceDiameter, entranceDepth, entranceAngle, floorThickness, outwardThickness
        case rimWidth, rimHeight, rimClearance, rimEndClearance, shellWall(Int)
        case profileWidth, profileHeight
        case columns, rows, columnSpacing, rowSpacing, gridAngle, axialStep, instances, patternCenterX, patternCenterY, sweep
        case pitchDiameter, seedAngle, alignmentGap, alignmentTwist, fitClearance
        case threadDiameter, threadPitch, threadLength, threadStartOffset, leadStarts, nutClearance
        case otherChamferDistance, chamferAngle, filletEndRadius, thinWallThickness, startOffset, endOffset, reverseDistance, reverseAngle, extrudeDraftAngle
        case coilDiameter, coilEndDiameter, coilWire, coilPitch, coilEndPitch, coilTurns, coilPhase, coilWall, coilStripThickness
        case gearTeeth, gearModule, gearBore, gearRim, gearThinning, gearPhase, gearPressure, gearProfileShift, gearHelix
        case gearKeyWidth, gearKeyDepth, gearKeyAngle
        case gearHubDiameter, gearHubStart, gearHubEnd
        case gearSpokeCount, gearSpokeWidth, gearSpokeInner, gearSpokeOuter, gearSpokeRadius, gearSpokeAngle
        case rackBase, rackTravel, rackLeftExtension, rackRightExtension
        case cornerRadius(Int), cornerSetback(Int)
        case filletMiddleRadius, filletMiddlePercent, filletStationRadius(Int), filletStationPercent(Int)

        // Station zero keeps the field identifiers used by single-station documents.
        public static func filletRadius(at index: Int) -> Self {
            index == 0 ? .filletMiddleRadius : .filletStationRadius(index)
        }
        public static func filletPercent(at index: Int) -> Self {
            index == 0 ? .filletMiddlePercent : .filletStationPercent(index)
        }

        case punchAlong(CADID), punchAcross(CADID), punchDiameter(CADID), punchSpan(CADID), punchLength(CADID), punchWidth(CADID)
        case punchAlongPitch(CADID), punchAcrossPitch(CADID), punchRowOffset(CADID), punchGridAngle(CADID)
        case punchCenterAlong(CADID), punchCenterAcross(CADID), punchSweep(CADID), punchRotation(CADID)
        case flange(SheetMetalParameters.Edge, SheetMetalParameters.Flange.Dimension)
        case sheetWidth, sheetRadius, sheetKFactor, sheetRun(Int), sheetBend(Int), sheetBendRadius(Int), sheetBendKFactor(Int), sheetBendAllowance(Int), sheetBendDeduction(Int)
        case frame(FrameMember.Dimension)
        case rolled(RolledSheet.Dimension)
        case stationCoordinate(Int, Int) // One-based station, zero-based axis.
        case rotation(Int), translation(Int), pivot(Int), sketchDimension(SketchDimensionField)
    }

    public let message: String; public let fields: [Field]; public let subshapeKey: String?; public let missingTangentEdges: [String]
    public var errorDescription: String? { message }

    public init(_ message: String, fields: Field...) { self.init(message, fields: fields) }

    public init(_ message: String, fields: [Field], subshapeKey: String? = nil, missingTangentEdges: [String] = []) {
        self.message = message; self.fields = fields; self.subshapeKey = subshapeKey; self.missingTangentEdges = missingTangentEdges
    }
}

public enum Dimensions {
    private static let directionMarks = CharacterSet(charactersIn: "\u{061C}\u{200E}\u{200F}")

    public static func length(_ text: String, unit: LengthUnit, locale: Locale = .current) throws -> Double {
        try evaluateExpression(text, kind: .length, unit: unit, locale: locale, resolve: nil).value
    }
    public static func angle(_ text: String, locale: Locale = .current) throws -> Double {
        try evaluateExpression(text, kind: .angle, unit: .mm, locale: locale, resolve: nil).value
    }
    public static func isDimensionLiteral(_ text: String, kind: ParameterKind, unit: LengthUnit,
                                          locale: Locale = .current) -> Bool {
        let inputUnit: DimensionExpression.Unit? = switch kind {
        case .length: .length(unit); case .angle: .degrees; case .number: nil
        }
        guard var parser = try? DimensionExpression(normalizedNumber(text), defaultUnit: inputUnit, locale: locale),
              let quantity = try? parser.evaluate(), !parser.hasArithmetic else { return false }
        return quantity.isBare || quantity.powers == (inputUnit?.powers ?? .scalar)
    }
    public static func format(_ millimeters: Double, unit: LengthUnit, locale: Locale = .current) -> String {
        formatEditable(millimeters / unit.multiplier, locale: locale)
    }
    public static func formatAngle(_ radians: Double, locale: Locale = .current) -> String {
        formatEditable(radians / .pi * 180, locale: locale)
    }
    public static func integer(_ text: String) -> Int? { try? count(text) }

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

    public static func count(_ text: String, locale: Locale = .current) throws -> Int {
        let normalized = normalizedNumber(text)
        if let value = Int(normalized.trimmingCharacters(in: .whitespacesAndNewlines)) { return value }
        var parser = try DimensionExpression(normalized, defaultUnit: nil, locale: locale)
        let result = try parser.evaluate()
        guard parser.hasArithmetic, result.powers == .scalar, let count = wholeCount(result.value) else {
            throw SketchError.invalid("Enter a whole number or an expression that evaluates to a whole number.")
        }
        return count
    }

    /// A ratio such as 0.3 mm / 0.1 mm can land one representable value
    /// below three. Keep fractional counts and out-of-range integers invalid.
    public static func wholeCount(_ value: Double) -> Int? {
        let nearest = value.rounded()
        guard value.isFinite, abs(value - nearest) <= min(4 * value.ulp, 1e-10) else { return nil }
        return Int(exactly: nearest)
    }

    static func canonicalFormula(_ text: String, locale: Locale) -> String {
        normalizedNumber(text).trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
    }

    static func parameterReferences(in text: String, locale: Locale) throws -> [Range<String.Index>] {
        var parser = try DimensionExpression(text, defaultUnit: nil, locale: locale)
        return try parser.scanParameterReferences()
    }

    static func explicitLengthFormula(_ text: String, unit: LengthUnit, locale: Locale,
                                      resolve: @escaping (String) throws -> ParameterValue) throws -> String {
        var parser = try DimensionExpression(text, defaultUnit: .length(unit), locale: locale, resolve: resolve)
        return try parser.materializeLengthUnit(unit)
    }

    public static func evaluateFormula(_ text: String, kind: ParameterKind, unit: LengthUnit, locale: Locale = .current,
                                       resolve: @escaping (String) throws -> ParameterValue) throws
        -> (value: Double, usesParameters: Bool) {
        try evaluateExpression(text, kind: kind, unit: unit, locale: locale, resolve: resolve)
    }

    private static func evaluateExpression(_ text: String, kind: ParameterKind, unit: LengthUnit, locale: Locale,
                                           resolve: ((String) throws -> ParameterValue)?) throws
        -> (value: Double, usesParameters: Bool) {
        let inputUnit: DimensionExpression.Unit? = switch kind {
        case .length: .length(unit); case .angle: .degrees; case .number: nil
        }
        var parser = try DimensionExpression(normalizedNumber(text), defaultUnit: inputUnit, locale: locale, resolve: resolve)
        let result = try parser.evaluate()
        if result.isBare, let inputUnit { return (try inputUnit.convert(result.value), parser.usesParameters) }
        guard result.powers == (inputUnit?.powers ?? .scalar) else {
            throw SketchError.invalid(kind == .angle ? "The expression must give an angle." : "The expression must give a \(kind.rawValue).")
        }
        return (result.value, parser.usesParameters)
    }

    private static func normalizedNumber(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 128 }) { return text }
        return text.unicodeScalars.reduce(into: "") { result, scalar in
            if directionMarks.contains(scalar) { return }
            switch scalar {
            case "\u{2212}": result.append("-")
            case "×": result.append("*")
            case "÷": result.append("/")
            case _ where scalar.properties.numericType == .decimal:
                if let value = Character(scalar).wholeNumberValue { result.append(String(value)) }
                else { result.unicodeScalars.append(scalar) }
            default: result.unicodeScalars.append(scalar)
            }
        }
    }
}

private struct DimensionExpression {
    struct Powers: Equatable {
        var length, angle: Int
        static let scalar = Powers(length: 0, angle: 0), length = Powers(length: 1, angle: 0), angle = Powers(length: 0, angle: 1)
    }

    enum Unit {
        case length(LengthUnit), degrees, radians
        init?(_ symbol: Substring) {
            switch symbol {
            case "deg", "°": self = .degrees; case "rad": self = .radians
            default: guard let length = LengthUnit(rawValue: String(symbol)) else { return nil }; self = .length(length)
            }
        }
        var powers: Powers { if case .length = self { .length } else { .angle } }
        func convert(_ value: Double) throws -> Double {
            switch self {
            case .length(let unit): try DimensionExpression.finite(value * unit.multiplier)
            case .degrees: try DimensionExpression.finite(value / 180 * .pi)
            case .radians: value
            }
        }
    }

    struct Quantity {
        var value: Double; var powers = Powers.scalar
        // A ratio of two explicit lengths is scalar, but cannot inherit a length unit.
        var isBare = true
        func applying(_ unit: Unit) throws -> Quantity { Quantity(value: try unit.convert(value), powers: unit.powers, isBare: false) }
    }

    private enum Function: String {
        case sin, cos, tan, asin, acos, atan, sqrt, abs
        var takesAngle: Bool { self == .sin || self == .cos || self == .tan }
    }

    private static func applying(_ function: Function, to argument: Quantity) throws -> Quantity {
        switch function {
        case .abs:
            return Quantity(value: abs(argument.value), powers: argument.powers, isBare: argument.isBare)
        case .sqrt:
            let powers = argument.powers
            guard powers.length.isMultiple(of: 2), powers.angle.isMultiple(of: 2) else {
                throw SketchError.invalid("sqrt needs even powers of each unit. For a length, take the square root of an area.")
            }
            guard argument.value >= 0 else { throw SketchError.invalid("sqrt needs a nonnegative value.") }
            return Quantity(value: sqrt(argument.value), powers: Powers(length: powers.length / 2, angle: powers.angle / 2),
                            isBare: argument.isBare)
        case .asin, .acos, .atan:
            guard argument.powers == .scalar else {
                throw SketchError.invalid("\(function.rawValue) needs a number without units or a ratio of like dimensions.")
            }
            let value = argument.value
            guard function == .atan || abs(value) <= 1 else {
                throw SketchError.invalid("\(function.rawValue) needs a value from −1 to 1.")
            }
            let radians = function == .atan ? atan(value) : (function == .asin ? asin(value) : acos(value))
            return Quantity(value: radians, powers: .angle, isBare: false)
        case .sin, .cos, .tan:
            guard argument.isBare || argument.powers == .angle else {
                throw SketchError.invalid("\(function.rawValue) needs an angle. Bare numbers are degrees.")
            }
            let radians = argument.isBare ? try Unit.degrees.convert(argument.value) : argument.value
            // Suppress only roundoff at quarter turns. Exact zeros also make
            // division by an axis projection fail instead of yielding a huge length.
            let tolerance = min(1e-12, 4 * radians.ulp)
            let value: Double
            if abs(cos(radians)) <= tolerance {
                guard function != .tan else { throw SketchError.invalid("tan is undefined at odd multiples of 90°.") }
                value = function == .cos ? 0 : sin(radians)
            } else if abs(sin(radians)) <= tolerance {
                value = function == .cos ? cos(radians) : 0
            } else {
                value = function == .sin ? sin(radians) : (function == .cos ? cos(radians) : tan(radians))
            }
            return Quantity(value: try finite(value), isBare: false)
        }
    }

    private var remaining: Substring
    private let decimal: String
    private var defaultUnit: Unit?
    private let resolve: ((String) throws -> ParameterValue)?
    private var referenceRanges: [Range<String.Index>]?
    private var implicitLengthRanges: [Range<String.Index>]?
    private(set) var hasArithmetic = false
    private(set) var usesParameters = false

    init(_ text: String, defaultUnit: Unit?, locale: Locale, resolve: ((String) throws -> ParameterValue)? = nil) throws {
        guard text.utf8.count <= 4096 else { throw SketchError.invalid("The dimension expression is too long.") }
        remaining = text[...]; decimal = locale.decimalSeparator ?? "."; self.defaultUnit = defaultUnit; self.resolve = resolve
    }

    mutating func evaluate() throws -> Quantity {
        let value = try sum(depth: 0)
        skipWhitespace()
        guard remaining.isEmpty else { throw Self.syntaxError }
        return value
    }

    mutating func scanParameterReferences() throws -> [Range<String.Index>] {
        referenceRanges = []
        _ = try evaluate()
        return referenceRanges ?? []
    }

    // Convert only the scalar subexpressions that inherit the authoring unit.
    // Multipliers and divisors remain dimensionless, even when a unit is promoted nearby.
    mutating func materializeLengthUnit(_ unit: LengthUnit) throws -> String {
        let source = remaining
        implicitLengthRanges = []
        let quantity = try evaluate()
        if quantity.isBare { return "(\(source)) \(unit.rawValue)" }
        guard quantity.powers == .length else { throw SketchError.invalid("The expression must give a length.") }
        var rewritten = "", start = source.startIndex
        for range in (implicitLengthRanges ?? []).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let operand = source[range]
            guard let first = operand.firstIndex(where: { !$0.isWhitespace }),
                  let last = operand.lastIndex(where: { !$0.isWhitespace }) else { continue }
            rewritten.append(contentsOf: source[start..<first])
            rewritten += "(\(source[first...last])) \(unit.rawValue)"
            start = source.index(after: last)
        }
        rewritten.append(contentsOf: source[start...])
        return rewritten
    }

    private mutating func sum(depth: Int) throws -> Quantity {
        let start = remaining.startIndex
        var left = try product(depth: depth)
        while true {
            let end = remaining.startIndex
            guard let operation = takeOperator(in: "+-") else { return left }
            let rightStart = remaining.startIndex
            var right = try product(depth: depth)
            if referenceRanges != nil { continue }
            if left.powers != right.powers, let unit = defaultUnit {
                if left.isBare && right.powers == unit.powers {
                    if case .length = unit { implicitLengthRanges?.append(start..<end) }
                    left = try left.applying(unit)
                } else if right.isBare && left.powers == unit.powers {
                    if case .length = unit { implicitLengthRanges?.append(rightStart..<remaining.startIndex) }
                    right = try right.applying(unit)
                }
            }
            guard left.powers == right.powers else { throw SketchError.invalid("Add or subtract values with compatible units.") }
            left.value = try Self.finite(left.value + (operation == "+" ? right.value : -right.value))
            left.isBare = left.isBare && right.isBare
        }
    }

    private mutating func product(depth: Int) throws -> Quantity {
        var left = try term(depth: depth)
        while let operation = takeOperator(in: "*/") {
            let right = try term(depth: depth)
            if referenceRanges != nil { continue }
            let sign = operation == "/" ? -1 : 1
            if sign < 0 {
                guard right.value != 0 else { throw SketchError.invalid("Division by zero is undefined.") }
                left.value = try Self.finite(left.value / right.value)
            } else {
                left.value = try Self.finite(left.value * right.value)
            }
            left.powers.length += sign * right.powers.length
            left.powers.angle += sign * right.powers.angle
            left.isBare = left.isBare && right.isBare
        }
        return left
    }

    private mutating func parenthesized(depth: Int, function: Function? = nil) throws -> Quantity {
        guard depth < 64 else { throw SketchError.invalid("The expression has too many nested parentheses.") }
        hasArithmetic = true
        let outerUnit = defaultUnit
        if function?.takesAngle == true { defaultUnit = .degrees }
        defer { defaultUnit = outerUnit }
        let argument = try sum(depth: depth + 1)
        guard take(")") else { throw SketchError.invalid("Close the open parenthesis in the expression.") }
        // Dependency scans must also work before the referenced values exist.
        guard let function, referenceRanges == nil else { return argument }
        return try Self.applying(function, to: argument)
    }

    private mutating func term(depth: Int) throws -> Quantity {
        var negative = false
        skipWhitespace()
        while let next = remaining.first, next == "+" || next == "-" {
            if next == "-" { negative.toggle() }
            remaining.removeFirst(); skipWhitespace()
        }
        var value: Quantity
        if take("(") {
            value = try parenthesized(depth: depth)
        } else if let first = remaining.first, first.isLetter || first == "_" {
            let name = remaining.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            remaining.removeFirst(name.count)
            if take("(") {
                guard let function = Function(rawValue: String(name)) else {
                    throw SketchError.invalid("Unknown function “\(name)”.")
                }
                value = try parenthesized(depth: depth, function: function)
            } else if let resolve {
                let named = try resolve(String(name))
                let powers: Powers = switch named.kind { case .length: .length; case .angle: .angle; case .number: .scalar }
                value = Quantity(value: named.value, powers: powers, isBare: false)
                usesParameters = true
            } else if referenceRanges != nil {
                referenceRanges?.append(name.startIndex..<name.endIndex)
                value = Quantity(value: 0, isBare: false)
            } else { throw Self.syntaxError }
        } else {
            value = Quantity(value: try number())
        }
        if negative { value.value = -value.value }
        skipWhitespace()
        let suffix = remaining.prefix { $0.isLetter || $0 == "°" }
        guard !suffix.isEmpty else { return value }
        guard let unit = Unit(suffix) else { throw SketchError.invalid("Unknown unit “\(suffix)”.") }
        remaining.removeFirst(suffix.count)
        if referenceRanges != nil { return value }
        guard value.isBare else { throw SketchError.invalid("Apply units to a value without units.") }
        return try value.applying(unit)
    }

    private mutating func number() throws -> Double {
        let whole = digits()
        var number = String(whole)
        if remaining.hasPrefix(decimal) {
            remaining.removeFirst(decimal.count)
            let fraction = digits()
            guard !fraction.isEmpty else { throw Self.syntaxError }
            number.append("."); number.append(contentsOf: fraction)
        } else if whole.isEmpty { throw Self.syntaxError }
        if remaining.first == "e" || remaining.first == "E" {
            number.append("e"); remaining.removeFirst()
            if let sign = remaining.first, sign == "+" || sign == "-" { number.append(sign); remaining.removeFirst() }
            let exponent = digits()
            guard !exponent.isEmpty else { throw Self.syntaxError }
            number.append(contentsOf: exponent)
        }
        guard let value = Double(number) else { throw Self.syntaxError }
        return try Self.finite(value)
    }

    private mutating func digits() -> Substring {
        let result = remaining.prefix { $0 >= "0" && $0 <= "9" }
        remaining.removeFirst(result.count)
        return result
    }

    private mutating func takeOperator(in operators: String) -> Character? {
        skipWhitespace()
        guard let next = remaining.first, operators.contains(next) else { return nil }
        hasArithmetic = true; remaining.removeFirst(); return next
    }

    private mutating func take(_ character: Character) -> Bool {
        skipWhitespace()
        guard remaining.first == character else { return false }
        remaining.removeFirst(); return true
    }

    private mutating func skipWhitespace() { remaining = remaining.drop(while: \.isWhitespace) }

    private static func finite(_ value: Double) throws -> Double {
        guard value.isFinite else { throw SketchError.invalid("The expression must give a finite value.") }
        return value
    }

    private static var syntaxError: SketchError { .invalid("Enter a number or an expression with +, −, ×, ÷, or parentheses.") }
}
