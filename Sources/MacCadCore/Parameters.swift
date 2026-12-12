import Foundation
import MacCadSketch

public enum ParameterKind: String, CaseIterable, Codable, Sendable {
    case length, angle, number
}

public struct ParameterValue: Equatable, Sendable {
    public let kind: ParameterKind
    public let value: Double
}

public struct ParameterFormula: Codable, Equatable, Sendable {
    public let text: String
    public let lengthUnit: LengthUnit
    static let wireLocale = Locale(identifier: "en_US_POSIX")

    public init(_ text: String, unit: LengthUnit, locale: Locale = .current) throws {
        if let decimal = locale.decimalSeparator, decimal != ".", text.contains(".") {
            throw SketchError.invalid("Use “\(decimal)” as the decimal separator, without digit grouping.")
        }
        self.text = Dimensions.canonicalFormula(text, locale: locale)
        guard (1...4096).contains(self.text.utf8.count) else {
            throw SketchError.invalid("Enter a parameter expression of up to 4096 characters.")
        }
        lengthUnit = unit
    }

    public func localized(locale: Locale = .current) -> String {
        text.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    /// Changes the evaluated value in model units, retaining the authoring units and formula dependencies.
    public func adjusted(from originalValue: Double, to newValue: Double, as kind: ParameterKind) throws -> Self {
        guard originalValue.isFinite, newValue.isFinite else {
            throw SketchError.invalid("Enter a finite parameter value.")
        }
        guard originalValue != newValue else { return self }

        if let literal = text.wholeMatch(of: #/(?:[+-]\s*)*(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?(\s*)(mm|cm|m|in|deg|°|rad)?/#) {
            let suffix = literal.2.map(String.init)
            let value: Double
            switch (kind, suffix) {
            case (.length, nil): value = newValue / lengthUnit.multiplier
            case (.length, let symbol?):
                guard let unit = LengthUnit(rawValue: symbol) else {
                    throw SketchError.invalid("The expression must give a length.")
                }
                value = newValue / unit.multiplier
            case (.angle, nil), (.angle, "deg"), (.angle, "°"): value = newValue / .pi * 180
            case (.angle, "rad"), (.number, nil): value = newValue
            default: throw SketchError.invalid("The expression must give a \(kind.rawValue).")
            }
            guard value.isFinite, value != 0 || newValue == 0 else {
                throw SketchError.invalid("The parameter value is out of range in its authoring unit.")
            }
            return try Self(Self.decimalLiteral(value) + literal.1 + (suffix ?? ""), unit: lengthUnit, locale: Self.wireLocale)
        }

        let delta = newValue - originalValue
        guard delta.isFinite else { throw SketchError.invalid("The parameter adjustment is out of range.") }
        let suffix = switch kind { case .length: " mm"; case .angle: " rad"; case .number: "" }
        return try Self(text + (delta < 0 ? " - " : " + ") + Self.decimalLiteral(abs(delta)) + suffix,
                        unit: lengthUnit, locale: Self.wireLocale)
    }

    private static func decimalLiteral(_ value: Double) -> String {
        // Double's shortest round-tripping representation is locale independent.
        // Expand its exponent to keep the resulting expression easy to edit.
        let sign = value < 0 ? "-" : ""
        let components = String(abs(value)).split(separator: "e")
        let mantissa = components[0].hasSuffix(".0") ? components[0].dropLast(2) : components[0]
        guard components.count == 2, let exponent = Int(components[1]) else { return sign + mantissa }
        let digits = mantissa.filter { $0 != "." }
        let point = mantissa.prefix { $0 != "." }.count + exponent
        if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
        if point >= digits.count { return sign + digits + String(repeating: "0", count: point - digits.count) }
        return sign + digits.prefix(point) + "." + digits.dropFirst(point)
    }

    func evaluate(as kind: ParameterKind, resolve: @escaping (String) throws -> ParameterValue) throws -> Double {
        try Dimensions.evaluateFormula(text, kind: kind, unit: lengthUnit, locale: Self.wireLocale, resolve: resolve).value
    }

    /// The named parameters referenced by the authored expression.
    public func references() throws -> Set<String> {
        Set(try Dimensions.parameterReferences(in: text, locale: Self.wireLocale).map { String(text[$0]) })
    }

    func renamingReference(_ oldName: String, to newName: String) throws -> Self {
        try remappingReferences([oldName: newName])
    }

    /// Replaces symbols in the original token ranges so swaps and overlapping
    /// names are resolved together.
    func remappingReferences(_ names: [String: String]) throws -> Self {
        let changes = names.filter { $0.key != $0.value }
        guard changes.keys.contains(where: text.contains) else { return self }
        var rewritten = "", start = text.startIndex
        for range in try Dimensions.parameterReferences(in: text, locale: Self.wireLocale) {
            guard let replacement = changes[String(text[range])] else { continue }
            rewritten.append(contentsOf: text[start..<range.lowerBound])
            rewritten.append(replacement)
            start = range.upperBound
        }
        guard start != text.startIndex else { return self }
        rewritten.append(contentsOf: text[start...])
        return try Self(rewritten, unit: lengthUnit, locale: Self.wireLocale)
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["text", "lengthUnit"])
        text = try object.get("text"); lengthUnit = try object.get("lengthUnit")
        guard (1...4096).contains(text.utf8.count), text == Dimensions.canonicalFormula(text, locale: Self.wireLocale) else {
            throw SketchError.invalid("Invalid saved parameter expression.")
        }
    }
}

public struct DocumentParameter: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let kind: ParameterKind
    public let formula: ParameterFormula
    public var id: String { name }

    public init(name: String, kind: ParameterKind, formula: ParameterFormula) {
        self.name = name; self.kind = kind; self.formula = formula
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["name", "kind", "formula"])
        self.init(name: try object.get("name"), kind: try object.get("kind"), formula: try object.get("formula"))
    }

    static func validateName(_ name: String) throws {
        guard name.utf8.count <= 64, name.range(of: #"\A[A-Za-z_][A-Za-z_0-9]*\z"#, options: .regularExpression) != nil,
              LengthUnit(rawValue: name) == nil, name != "deg", name != "rad" else {
            throw SketchError.invalid("Use a parameter name like stock_width, with letters, digits, and underscores.")
        }
    }

    public static func values(of parameters: [Self]) throws -> [String: ParameterValue] {
        guard parameters.count <= 128 else { throw SketchError.invalid("A document can have up to 128 named parameters.") }
        var sources: [String: Self] = [:]
        for parameter in parameters {
            try validateName(parameter.name)
            guard sources.updateValue(parameter, forKey: parameter.name) == nil else {
                throw SketchError.invalid("A parameter named “\(parameter.name)” already exists.")
            }
        }
        var values: [String: ParameterValue] = [:], path: [String] = []
        func resolve(_ name: String) throws -> ParameterValue {
            if let value = values[name] { return value }
            guard let source = sources[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
            if let start = path.firstIndex(of: name) {
                throw SketchError.invalid("Parameter cycle: \((path[start...] + [name]).joined(separator: " → ")).")
            }
            path.append(name)
            defer { path.removeLast() }
            let value = ParameterValue(kind: source.kind, value: try source.formula.evaluate(as: source.kind, resolve: resolve))
            values[name] = value
            return value
        }
        for parameter in parameters { _ = try resolve(parameter.name) }
        return values
    }
}

public struct ParameterUsage: Equatable, Sendable {
    public struct FeatureUse: Equatable, Identifiable, Sendable {
        public let id: CADID
        public let name: String
        public let isLinked: Bool
    }

    public struct DrawingUse: Equatable, Identifiable, Sendable {
        public let id: CADID
        public let name: String
    }

    public fileprivate(set) var parameters: [String] = []
    public fileprivate(set) var features: [FeatureUse] = []
    public fileprivate(set) var drawings: [DrawingUse] = []
    public init() {}
}

extension PartManifest {
    public func parameterUsage() throws -> [String: ParameterUsage] {
        let definitions = parameters ?? []
        guard !definitions.isEmpty else { return [:] }
        var upstream: [String: Set<String>] = [:]
        for definition in definitions { upstream[definition.name] = try definition.formula.references() }

        func includingSources(_ direct: Set<String>) -> Set<String> {
            var all = direct, pending = Array(direct)
            while let name = pending.popLast() {
                for source in upstream[name] ?? [] where all.insert(source).inserted { pending.append(source) }
            }
            return all
        }

        var result: [String: ParameterUsage] = [:]
        for definition in definitions {
            for name in includingSources(upstream[definition.name] ?? []) where name != definition.name {
                result[name, default: .init()].parameters.append(definition.name)
            }
        }
        var usedByFeature: [CADID: Set<String>] = [:]
        for feature in features {
            var references: Set<String> = []
            for expression in feature.expressions { references.formUnion(try expression.formula.references()) }
            let linked = includingSources(references)
            let all = feature.inputs.compactMap(\.producer).reduce(into: linked) { $0.formUnion(usedByFeature[$1] ?? []) }
            if !all.isEmpty { usedByFeature[feature.id] = all }
            for name in all {
                result[name, default: .init()].features.append(.init(id: feature.id, name: feature.name, isLinked: linked.contains(name)))
            }
        }
        for drawing in shopDrawings {
            guard case .coordinateFormula(let formula) = drawing.sectionPosition else { continue }
            let name = bodies.first { $0.id == drawing.bodyID }?.name ?? "Unavailable Body"
            let use = ParameterUsage.DrawingUse(id: drawing.bodyID, name: name)
            for parameter in try includingSources(formula.references()) where upstream[parameter] != nil {
                result[parameter, default: .init()].drawings.append(use)
            }
        }
        return result
    }
}

public struct FeatureExpression: Codable, Equatable, Sendable {
    public let field: ModelInputError.Field
    public let formula: ParameterFormula

    public init(field: ModelInputError.Field, formula: ParameterFormula) { self.field = field; self.formula = formula }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["field", "formula"])
        self.init(field: try object.get("field"), formula: try object.get("formula"))
    }
}

public enum SketchPatternDimension: String, Codable, Hashable, Sendable, CaseIterable {
    case columns, rows, columnSpacing, rowSpacing
    case instances, centerX, centerY, sweep

    public static let rectangularFields: [Self] = [.columns, .rows, .columnSpacing, .rowSpacing]
    public static let circularFields: [Self] = [.instances, .centerX, .centerY, .sweep]

    public var parameterKind: ParameterKind {
        switch self {
        case .columns, .rows, .instances: .number
        case .columnSpacing, .rowSpacing, .centerX, .centerY: .length
        case .sweep: .angle
        }
    }
}

public enum SketchDimensionField: Codable, Hashable, Sendable {
    case scalar(CADID), coordinate(CADID, Int), outlineOffset(CADID), pattern(CADID, SketchPatternDimension)

    /// The identity of the constraint or linked geometry that owns this dimension.
    public var constraint: CADID {
        switch self { case .scalar(let id), .coordinate(let id, _), .outlineOffset(let id), .pattern(let id, _): id }
    }

    public static func fields(of constraint: SketchConstraint) -> [Self] {
        switch constraint.value {
        case .scalar where constraint.kind.hasScalar: [.scalar(constraint.id)]
        case .point where constraint.kind == .fixPoint: [.coordinate(constraint.id, 0), .coordinate(constraint.id, 1)]
        default: []
        }
    }
}

extension [String: ParameterValue] {
    func resolve(_ name: String) throws -> ParameterValue {
        guard let value = self[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
        return value
    }
}

public extension SketchMirror {
    func dimensionFormulas(copying originals: [SketchDimensionField: ParameterFormula], from source: SketchDraft,
                           parameters: [String: ParameterValue]) throws -> [SketchDimensionField: ParameterFormula] {
        guard !originals.isEmpty else { return originals }
        let locale = ParameterFormula.wireLocale
        func formulaError(_ error: Error, for constraint: SketchConstraint) -> ModelInputError {
            ModelInputError("Cannot preserve the \(constraint.kind.title.lowercased()) formula while mirroring. \(error.localizedDescription)",
                            fields: SketchDimensionField.fields(of: constraint).map(ModelInputError.Field.sketchDimension))
        }

        var copied = originals
        for constraint in source.constraints {
            guard let destination = constraintIDs[constraint.id] else { continue }
            switch constraint.value {
            case .scalar:
                guard let formula = originals[.scalar(constraint.id)] else { continue }
                if constraint.kind == .angle {
                    do {
                        let reflected = try ParameterFormula("360 deg - (\(formula.text))", unit: formula.lengthUnit, locale: locale)
                        _ = try reflected.evaluate(as: .angle, resolve: parameters.resolve)
                        copied[.scalar(destination)] = reflected
                    } catch { throw formulaError(error, for: constraint) }
                } else { copied[.scalar(destination)] = formula }
            case .point(let point):
                let inputs = (0..<2).map { originals[.coordinate(constraint.id, $0)] }
                guard inputs.contains(where: { $0 != nil }) else { continue }
                do {
                    let formulas = try transformedCoordinateFormulas(inputs, point: point, x: reflectionX, y: reflectionY,
                                                                     translation: translation, parameters: parameters)
                    for (axis, formula) in formulas.enumerated() {
                        if let formula { copied[.coordinate(destination, axis)] = formula }
                    }
                } catch { throw formulaError(error, for: constraint) }
            case nil: continue
            }
        }
        return copied
    }
}

public extension SketchTranslation {
    func transportingRotationFormulas(_ originals: [SketchDimensionField: ParameterFormula], from source: SketchDraft,
                                       parameters: [String: ParameterValue]) throws -> [SketchDimensionField: ParameterFormula] {
        guard let rotation, !originals.isEmpty else { return originals }
        return try transportingFixedPointFormulas(originals, from: source, parameters: parameters,
                                                   x: rotation.x, y: rotation.y, translation: rotation.translation, action: "rotating")
    }

    func transportingScaleFormulas(_ originals: [SketchDimensionField: ParameterFormula], from source: SketchDraft,
                                    parameters: [String: ParameterValue]) throws -> [SketchDimensionField: ParameterFormula] {
        guard let scale, !originals.isEmpty else { return originals }
        let factor = scale.factor
        var result = try transportingFixedPointFormulas(originals, from: source, parameters: parameters,
                                                         x: Point2(factor, 0), y: Point2(0, factor),
                                                         translation: scale.translation, action: "scaling")
        for constraint in source.constraints where scaledLinearConstraints.contains(constraint.id) {
            let field = SketchDimensionField.scalar(constraint.id)
            guard let original = originals[field] else { continue }
            do {
                let scaled = try ParameterFormula("\(factor) * (\(original.text))", unit: original.lengthUnit,
                                                   locale: ParameterFormula.wireLocale)
                _ = try scaled.evaluate(as: .length, resolve: parameters.resolve)
                result[field] = scaled
            } catch {
                throw ModelInputError("Cannot preserve the \(constraint.kind.title.lowercased()) formula while scaling. \(error.localizedDescription)",
                                      fields: .sketchDimension(field))
            }
        }
        return result
    }

    private func transportingFixedPointFormulas(_ originals: [SketchDimensionField: ParameterFormula], from source: SketchDraft,
                                                parameters: [String: ParameterValue], x: Point2, y: Point2,
                                                translation: Point2, action: String) throws -> [SketchDimensionField: ParameterFormula] {
        var result = originals
        for constraint in source.constraints where translatedFixedConstraints.contains(constraint.id) {
            guard case .point(let point) = constraint.value else { continue }
            let fields = (0..<2).map { SketchDimensionField.coordinate(constraint.id, $0) }
            let inputs = fields.map { originals[$0] }
            guard inputs.contains(where: { $0 != nil }) else { continue }
            do {
                let formulas = try transformedCoordinateFormulas(inputs, point: point, x: x, y: y,
                                                                 translation: translation, parameters: parameters)
                for (field, formula) in zip(fields, formulas) { result[field] = formula }
            } catch {
                throw ModelInputError("Cannot preserve the fixed-point formula while \(action). \(error.localizedDescription)",
                                      fields: fields.map(ModelInputError.Field.sketchDimension))
            }
        }
        return result
    }
}

private func transformedCoordinateFormulas(_ inputs: [ParameterFormula?], point: Point2,
                                           x: Point2, y: Point2, translation: Point2,
                                           parameters: [String: ParameterValue]) throws -> [ParameterFormula?] {
    let locale = ParameterFormula.wireLocale
    let explicitInputs = try inputs.map { formula in
        try formula.map { try Dimensions.explicitLengthFormula($0.text, unit: $0.lengthUnit, locale: locale, resolve: parameters.resolve) }
    }
    return try (0..<2).map { axis in
        let coefficients = Point2(x[axis], y[axis])
        let linked = (0..<2).filter { coefficients[$0] != 0 && explicitInputs[$0] != nil }
        guard !linked.isEmpty else { return nil }
        let constant = (0..<2).filter { inputs[$0] == nil }.reduce(translation[axis]) {
            $0.addingProduct(coefficients[$1], point[$1])
        }
        if linked.count == 1, let input = linked.first, coefficients[input] == 1, constant == 0 { return inputs[input] }
        let terms = linked.compactMap { input in explicitInputs[input].map { (coefficients[input], "(\($0))") } }
        let formula = try ParameterFormula(combinedCoordinate(terms, constant: constant), unit: .mm, locale: locale)
        _ = try formula.evaluate(as: .length, resolve: parameters.resolve)
        return formula
    }
}

private func combinedCoordinate(_ terms: [(coefficient: Double, formula: String)], constant: Double) -> String {
    var expression = constant == 0 ? "" : "\(constant) mm"
    for term in terms {
        if expression.isEmpty { if term.coefficient < 0 { expression = "-" } }
        else { expression += term.coefficient < 0 ? " - " : " + " }
        let magnitude = abs(term.coefficient)
        if magnitude != 1 { expression += "\(magnitude) * " }
        expression += term.formula
    }
    return expression
}

public extension SketchOutlineOffset {
    func dimensionFormulas(copying originals: [SketchDimensionField: ParameterFormula], from source: SketchDraft,
                           distance: Double, distanceFormula: ParameterFormula?, outward: Bool,
                           parameters: [String: ParameterValue]) throws -> [SketchDimensionField: ParameterFormula] {
        let namedDistance = try distanceFormula.flatMap { try $0.references().isEmpty ? nil : $0 }
        guard sourceIDs.count == 1, let original = source.entities.first(where: { sourceIDs.contains($0.id) }),
              case .circle(let center, let radius) = original.curve else {
            guard namedDistance == nil else {
                throw ModelInputError("Use a length expression without parameter names for line and arc outlines.", fields: .amount)
            }
            return originals
        }
        guard !originals.isEmpty || namedDistance != nil else { return originals }
        guard copiedIDs.count == 1, let copy = draft.entities.first(where: { copiedIDs.contains($0.id) }),
              case .circle(_, let copiedRadius) = copy.curve,
              let radiusConstraint = draft.constraints.first(where: { $0.kind == .radius && $0.refs == [.init(copy.id, .entity)] }),
              let centerConstraint = draft.constraints.first(where: { $0.kind == .fixPoint && $0.refs == [.init(copy.id, .center)] }) else {
            throw SketchError.invalid("The offset circle is missing its radius or center dimension.")
        }

        let locale = ParameterFormula.wireLocale
        func matchingFormula(_ field: SketchDimensionField, value: Double) throws -> ParameterFormula? {
            guard let formula = originals[field],
                  abs(try formula.evaluate(as: .length, resolve: parameters.resolve) - value) <= SketchSolver.linearTolerance else { return nil }
            return formula
        }
        func lengthText(_ formula: ParameterFormula?, or millimeters: Double) throws -> String {
            guard let formula else { return "\(millimeters) mm" }
            return try Dimensions.explicitLengthFormula(formula.text, unit: formula.lengthUnit, locale: locale, resolve: parameters.resolve)
        }

        var formulas = originals
        if let centerSource = source.constraints.first(where: { $0.kind == .fixPoint && $0.refs == [.init(original.id, .center)] }) {
            for axis in 0..<2 {
                if let formula = try matchingFormula(.coordinate(centerSource.id, axis), value: center[axis]) {
                    formulas[.coordinate(centerConstraint.id, axis)] = formula
                }
            }
        }
        let radiusSource = source.constraints.first { $0.kind == .radius && $0.refs == [.init(original.id, .entity)] }
        let sourceRadiusFormula = try radiusSource.flatMap { try matchingFormula(.scalar($0.id), value: radius) }
        if sourceRadiusFormula != nil || namedDistance != nil {
            let originalRadius = try lengthText(sourceRadiusFormula, or: radius)
            let difference = try lengthText(namedDistance, or: distance)
            let formula = try ParameterFormula("(\(originalRadius)) \(outward ? "+" : "-") (\(difference))", unit: .mm, locale: locale)
            guard abs(try formula.evaluate(as: .length, resolve: parameters.resolve) - copiedRadius) <= SketchSolver.linearTolerance else {
                throw ModelInputError("Preview the offset again with the current distance.", fields: .amount)
            }
            formulas[.scalar(radiusConstraint.id)] = formula
        }
        return formulas
    }
}

extension Feature.Parameters {
    public var expressionFields: [(ModelInputError.Field, ParameterKind)] {
        func patternFields(_ pattern: CutPattern?) -> [(ModelInputError.Field, ParameterKind)] {
            switch pattern {
            case .rectangular: [(.columns, .number), (.rows, .number), (.columnSpacing, .length), (.rowSpacing, .length)]
            case .circular: [(.instances, .number), (.patternCenterX, .length), (.patternCenterY, .length), (.sweep, .angle)]
            case nil: []
            }
        }
        switch self {
        case .extrude(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = p.extent == .distance ? [(.amount, .length)] : []
            if p.thinWallThickness != nil { fields.append((.thinWallThickness, .length)) }
            if p.startOffset != nil { fields.append((.startOffset, .length)) }
            if p.endOffset != nil { fields.append((.endOffset, .length)) }
            if p.reverseDistance != nil { fields.append((.reverseDistance, .length)) }
            if p.draftAngle != nil { fields.append((.extrudeDraftAngle, .angle)) }
            return fields + patternFields(p.pattern)
        case .bodyPattern(let p): return patternFields(p.pattern)
        case .repeatFeature(let p):
            let count = (p.countField, ParameterKind.number)
            return p.arrangement == .circular ? patternFields(p.cutPattern) : [count, (p.spacingField, .length)]
        case .bodyScale(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [(.amount, .number)]
            if case .custom? = p.pivot { fields += (0..<3).map { (.pivot($0), .length) } }
            return fields
        case .revolve(let p): return [(.amount, .angle)] + patternFields(p.pattern)
        case .draft: return [(.amount, .angle)]
        case .thread(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = p.size == nil ? [(.threadDiameter, .length), (.threadPitch, .length)] : []
            fields.append((.threadLength, .length))
            if p.usesAdvancedGeometry { fields.append((.threadStartOffset, .length)) }
            return fields
        case .socketHeadFastener: return [(.amount, .length)]
        case .leadScrew: return [(.threadDiameter, .length), (.threadPitch, .length), (.threadLength, .length), (.leadStarts, .number)]
        case .matchingNut: return [(.threadLength, .length), (.nutClearance, .length)]
        case .sweep(let p): return p.wallThickness == nil ? [] : [(.amount, .length)]
        case .loftOnBody(let p): return p.wallThickness == nil ? [] : [(.amount, .length)]
        case .fillet, .chamfer, .bodyMirror, .bodySplit, .hollowLoft: return [(.amount, .length)]
        case .variableFillet: return [(.amount, .length), (.filletEndRadius, .length)]
        case .twoDistanceChamfer: return [(.amount, .length), (.otherChamferDistance, .length)]
        case .distanceAngleChamfer: return [(.amount, .length), (.chamferAngle, .angle)]
        case .shell(let p):
            return p.floorThickness == nil ? [(.amount, .length)] : [(.amount, .length), (.floorThickness, .length)]
        case .fittedPart: return [(.fitClearance, .length), (.amount, .length)]
        case .transform(let p), .bodyInstance(let p):
            if case .transform = self, p.faceAlignment != nil { return [(.alignmentGap, .length), (.alignmentTwist, .angle)] }
            var fields = (0..<3).map { (ModelInputError.Field.rotation($0), ParameterKind.angle) }
            fields += (0..<3).map { (.translation($0), .length) }
            if case .custom? = p.pivot { fields += (0..<3).map { (.pivot($0), .length) } }
            return fields
        case .hole(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = if p.sketchCenters != nil { [] }
                else if p.pitchCircle != nil { [(.pitchDiameter, .length), (.seedAngle, .angle)] }
                else { [(.centerX, .length), (.centerY, .length)] }
            if p.preset == nil { fields.append((.diameter, .length)) }
            if case .blind = p.depth { fields.append((.blindDepth, .length)) }
            if p.endOffset != nil { fields.append((.endOffset, .length)) }
            if p.drillPointAngle != nil { fields.append((.drillPointAngle, .angle)) }
            switch p.entrance {
            case .standard: break
            case .counterbore: fields += [(.entranceDiameter, .length), (.entranceDepth, .length)]
            case .countersink: fields += [(.entranceDiameter, .length), (.entranceAngle, .angle)]
            }
            return fields + patternFields(p.pattern)
        case .sketch(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [(.planeOffset, .length)]
            if p.planeAngle != nil { fields.append((.planeAngle, .angle)) }
            if p.pathAngle != nil { fields.append((.pathAngle, .angle)) }
            if p.pathDistance != nil { fields.append((.pathDistance, .length)) }
            fields += p.outlineOffsets.map { (.sketchDimension(.outlineOffset($0.id)), .length) }
            func sketchPatternFields(_ id: CADID, _ dimensions: [SketchPatternDimension]) -> [(ModelInputError.Field, ParameterKind)] {
                dimensions.map { (.sketchDimension(.pattern(id, $0)), $0.parameterKind) }
            }
            fields += p.rectangularPatterns.flatMap { sketchPatternFields($0.id, SketchPatternDimension.rectangularFields) }
            fields += p.circularPatterns.flatMap { sketchPatternFields($0.id, SketchPatternDimension.circularFields) }
            return fields + p.constraints.flatMap { constraint in
                SketchDimensionField.fields(of: constraint).map { (.sketchDimension($0), constraint.kind == .angle ? .angle : .length) }
            }
        case .loft, .boolean, .importSTEP: return []
        }
    }

    func resolving(_ expressions: [FeatureExpression], parameters: [String: ParameterValue]) throws -> Self {
        guard !expressions.isEmpty else { return self }
        let kinds = Dictionary(expressionFields, uniquingKeysWith: { first, _ in first })
        var values: [ModelInputError.Field: Double] = [:]
        for expression in expressions {
            let field = expression.field
            guard values[field] == nil, let kind = kinds[field] else {
                throw ModelInputError("An expression refers to an unavailable or repeated dimension.", fields: field)
            }
            do { values[field] = try expression.formula.evaluate(as: kind, resolve: parameters.resolve) }
            catch { throw ModelInputError(error.localizedDescription, fields: field) }
        }
        func value(_ field: ModelInputError.Field, _ fallback: Double) -> Double { values[field] ?? fallback }
        func resolveOptional(_ current: Double?, _ field: ModelInputError.Field, validate: (Double) throws -> Void) throws -> Double? {
            guard let current else { return nil }
            let resolved = value(field, current)
            try validate(resolved)
            return resolved
        }
        func count(_ field: ModelInputError.Field, _ fallback: Int, message: String = "A pattern count must give a whole number.") throws -> Int {
            guard let result = values[field] else { return fallback }
            guard let integer = Int(exactly: result) else {
                throw ModelInputError(message, fields: field)
            }
            return integer
        }
        func resolvedPattern(_ pattern: CutPattern) throws -> CutPattern {
            switch pattern {
            case .rectangular(let p):
                let columns = try count(.columns, p.columns), rows = try count(.rows, p.rows)
                return .rectangular(try RectangularCutPattern(columns: columns, rows: rows,
                    columnSpacing: columns == 1 ? 0 : value(.columnSpacing, p.columns == 1 ? 15 : p.columnSpacing),
                    rowSpacing: rows == 1 ? 0 : value(.rowSpacing, p.rows == 1 ? 15 : p.rowSpacing)))
            case .circular(let p):
                return .circular(try CircularCutPattern(count: count(.instances, p.count),
                    center: Point2(value(.patternCenterX, p.center.x), value(.patternCenterY, p.center.y)),
                    sweep: value(.sweep, p.sweep)))
            }
        }
        func length(_ fallback: Double) throws -> Double {
            try requireInRange(value(.amount, fallback), ModelLimits.positiveLength, "Enter a length from 0.001 to 100,000 mm.", fields: .amount)
        }
        func resolveSketchPatterns<P>(_ patterns: [P], id: (P) -> CADID, dimensions: [SketchPatternDimension],
                                      build: (P, (SketchPatternDimension) -> ModelInputError.Field) throws -> P) throws -> [P] {
            try patterns.map { pattern in
                let patternId = id(pattern)
                func field(_ dim: SketchPatternDimension) -> ModelInputError.Field { .sketchDimension(.pattern(patternId, dim)) }
                let driven = dimensions.map(field).filter { values[$0] != nil }
                guard !driven.isEmpty else { return pattern }
                do { return try build(pattern, field) }
                catch let error as ModelInputError { throw error }
                catch { throw ModelInputError(error.localizedDescription, fields: driven) }
            }
        }
        switch self {
        case .sketch(var p):
            p.planeOffset = value(.planeOffset, p.planeOffset)
            try SketchParameters.validatePlaneOffset(p.planeOffset)
            p.planeAngle = try resolveOptional(p.planeAngle, .planeAngle, validate: SketchParameters.validatePlaneAngle)
            p.pathAngle = try resolveOptional(p.pathAngle, .pathAngle, validate: SketchParameters.validatePathAngle)
            p.pathDistance = try resolveOptional(p.pathDistance, .pathDistance, validate: SketchParameters.validatePathDistance)
            for index in p.outlineOffsets.indices {
                let field = ModelInputError.Field.sketchDimension(.outlineOffset(p.outlineOffsets[index].id))
                guard let distance = values[field] else { continue }
                p.outlineOffsets[index].distance = try requireInRange(
                    distance, SketchConstraint.linearDimensionRange, "Outline offset distance must be from 0.001 to 200,000 mm.", fields: field)
            }
            p.rectangularPatterns = try resolveSketchPatterns(p.rectangularPatterns, id: \.id,
                                                              dimensions: SketchPatternDimension.rectangularFields) { pattern, field in
                try SketchRectangularPattern(id: pattern.id, sourceIDs: pattern.sourceIDs,
                    columns: count(field(.columns), pattern.columns), rows: count(field(.rows), pattern.rows),
                    columnSpacing: value(field(.columnSpacing), pattern.columnSpacing),
                    rowSpacing: value(field(.rowSpacing), pattern.rowSpacing))
            }
            p.circularPatterns = try resolveSketchPatterns(p.circularPatterns, id: \.id,
                                                           dimensions: SketchPatternDimension.circularFields) { pattern, field in
                try SketchCircularPattern(id: pattern.id, sourceIDs: pattern.sourceIDs,
                    count: count(field(.instances), pattern.count),
                    center: Point2(value(field(.centerX), pattern.center.x), value(field(.centerY), pattern.center.y)),
                    sweep: value(field(.sweep), pattern.sweep))
            }
            for index in p.constraints.indices {
                let constraint = p.constraints[index]
                switch constraint.value {
                case .scalar(let old):
                    let field = ModelInputError.Field.sketchDimension(.scalar(constraint.id))
                    guard let amount = values[field] else { continue }
                    let valid = switch constraint.kind {
                    case .angle: amount > 0 && amount < 2 * .pi
                    case .radius: Curve.supportedRadiusRange.contains(amount)
                    case .horizontalDistance, .verticalDistance: SketchConstraint.axisDistanceRange.contains(amount)
                    default: SketchConstraint.linearDimensionRange.contains(amount)
                    }
                    guard valid else {
                        throw ModelInputError("\(constraint.kind.title) evaluates outside the driving dimension range.", fields: field)
                    }
                    if amount != old { p.constraints[index].value = .scalar(amount) }
                case .point(let point):
                    p.constraints[index].value = .point(Point2(value(.sketchDimension(.coordinate(constraint.id, 0)), point.x),
                                                               value(.sketchDimension(.coordinate(constraint.id, 1)), point.y)))
                case nil: break
                }
            }
            return .sketch(p)
        case .extrude(var p):
            p.distance = try length(p.distance); p.pattern = try p.pattern.map(resolvedPattern)
            p.thinWallThickness = try resolveOptional(p.thinWallThickness, .thinWallThickness, validate: ExtrudeParameters.validateThinWallThickness)
            p.startOffset = try resolveOptional(p.startOffset, .startOffset, validate: ExtrudeParameters.validateStartOffset)
            p.endOffset = try resolveOptional(p.endOffset, .endOffset, validate: ExtrudeParameters.validateEndOffset)
            p.reverseDistance = try resolveOptional(p.reverseDistance, .reverseDistance) {
                try ExtrudeParameters.validateTwoSides(forward: p.distance, reverse: $0)
            }
            p.draftAngle = try resolveOptional(p.draftAngle, .extrudeDraftAngle, validate: ExtrudeParameters.validateDraftAngle)
            return .extrude(p)
        case .bodyPattern(let p):
            let pattern = try resolvedPattern(p.pattern)
            if let plane = p.plane { return .bodyPattern(try BodyPatternParameters(plane: plane, pattern: pattern, result: p.result)) }
            guard let frame = p.faceFrame else { throw SketchError.invalid("The body pattern plane is missing.") }
            return .bodyPattern(try BodyPatternParameters(faceFrame: frame, pattern: pattern, result: p.result))
        case .repeatFeature(let p):
            return .repeatFeature(try FeatureRepeatParameters(mode: p.mode, arrangement: p.arrangement,
                count: count(p.countField, p.count), spacing: value(p.spacingField, p.spacing),
                center: Point2(value(.patternCenterX, p.center.x), value(.patternCenterY, p.center.y)), sweep: value(.sweep, p.sweep)))
        case .bodyScale(let p):
            var pivot = p.pivot
            if case .custom(var point)? = pivot {
                for axis in 0..<3 { point[axis] = value(.pivot(axis), point[axis]) }
                pivot = .custom(point)
            }
            return .bodyScale(try BodyScaleParameters(factor: value(.amount, p.factor), pivot: pivot))
        case .bodyMirror(let p): return .bodyMirror(try BodyMirrorParameters(offset: value(.amount, p.offset), result: p.result))
        case .bodySplit(let p): return .bodySplit(try BodySplitParameters(offset: value(.amount, p.offset), result: p.result))
        case .shell(let p):
            return .shell(try ShellParameters(thickness: value(.amount, p.thickness),
                                              floorThickness: p.floorThickness.map { value(.floorThickness, $0) }))
        case .draft(let p): return .draft(try DraftParameters(angle: value(.amount, p.angle)))
        case .thread(let p):
            return .thread(try ThreadParameters(nominalDiameter: value(.threadDiameter, p.nominalDiameter),
                                                pitch: value(.threadPitch, p.pitch), length: value(.threadLength, p.length),
                                                size: p.size, hand: p.hand,
                                                startOffset: p.startOffset.map { value(.threadStartOffset, $0) }))
        case .socketHeadFastener(let p):
            return .socketHeadFastener(try SocketHeadFastenerParameters(size: p.size, length: value(.amount, p.length)))
        case .leadScrew(let p):
            return .leadScrew(try LeadScrewParameters(family: p.family, nominalDiameter: value(.threadDiameter, p.nominalDiameter),
                                                      pitch: value(.threadPitch, p.pitch),
                                                      starts: count(.leadStarts, p.starts, message: "Thread starts must give a whole number."),
                                                      hand: p.hand, length: value(.threadLength, p.length)))
        case .matchingNut(let p):
            return .matchingNut(try MatchingNutParameters(length: value(.threadLength, p.length),
                                                          radialClearance: value(.nutClearance, p.radialClearance)))
        case .hollowLoft(let thickness):
            let resolved = value(.amount, thickness)
            try Feature.validateLoftWallThickness(resolved)
            return .hollowLoft(wallThickness: resolved)
        case .loftOnBody(let p):
            return .loftOnBody(try .init(mode: p.mode, wallThickness: p.wallThickness.map { value(.amount, $0) }))
        case .sweep(let p):
            return .sweep(try SweepParameters(pathEntityIds: p.pathEntityIds,
                                              wallThickness: p.wallThickness.map { value(.amount, $0) }, mode: p.mode,
                                              closesAtStation: p.closesAtStation))
        case .revolve(var p):
            p.angle = value(.amount, p.angle)
            try requireInRange(abs(p.angle), ModelLimits.sweepAngle, "Enter a nonzero angle up to 360°.", fields: .amount)
            p.pattern = try p.pattern.map(resolvedPattern)
            return .revolve(p)
        case .fillet(let p): return .fillet(try length(p))
        case .variableFillet(let p):
            return .variableFillet(try .init(startRadius: value(.amount, p.startRadius), endRadius: value(.filletEndRadius, p.endRadius),
                                             startVertexKey: p.startVertexKey, endVertexKey: p.endVertexKey))
        case .chamfer(let p): return .chamfer(try length(p))
        case .twoDistanceChamfer(let p):
            return .twoDistanceChamfer(try .init(distance: value(.amount, p.distance), otherDistance: value(.otherChamferDistance, p.otherDistance)))
        case .distanceAngleChamfer(let p):
            return .distanceAngleChamfer(try .init(distance: value(.amount, p.distance), angle: value(.chamferAngle, p.angle)))
        case .fittedPart(let p):
            return .fittedPart(try FittedPartParameters(kind: p.kind, clearance: value(.fitClearance, p.clearance),
                                                        thickness: value(.amount, p.thickness), followsSource: p.followsSource,
                                                        fixedPlacement: p.fixedPlacement))
        case .transform(var p), .bodyInstance(var p):
            if let alignment = p.faceAlignment {
                guard case .transform = self else { throw SketchError.invalid("A linked instance requires a rigid placement.") }
                return .transform(.init(faceAlignment: try .init(gap: value(.alignmentGap, alignment.gap),
                                                                 twist: value(.alignmentTwist, alignment.twist),
                                                                 normalRelation: alignment.normalRelation,
                                                                 referenceKind: alignment.referenceKind)))
            }
            for axis in 0..<3 {
                p.rotation[axis] = value(.rotation(axis), p.rotation[axis])
                p.translation[axis] = value(.translation(axis), p.translation[axis])
            }
            if case .custom(var pivot)? = p.pivot {
                for axis in 0..<3 { pivot[axis] = value(.pivot(axis), pivot[axis]) }
                p.pivot = .custom(pivot)
            }
            try p.validatePivot()
            if case .bodyInstance = self { return .bodyInstance(p) }
            return .transform(p)
        case .hole(let p):
            let depth: HoleParameters.Depth = if case .blind(let old) = p.depth { .blind(value(.blindDepth, old)) } else { p.depth }
            let entrance: HoleParameters.Entrance = switch p.entrance {
            case .standard: .standard
            case .counterbore(let d, let depth): .counterbore(diameter: value(.entranceDiameter, d), depth: value(.entranceDepth, depth))
            case .countersink(let d, let angle): .countersink(diameter: value(.entranceDiameter, d), angle: value(.entranceAngle, angle))
            }
            let pitchCircle = try p.pitchCircle.map {
                try HoleParameters.PitchCircle(diameter: value(.pitchDiameter, $0.diameter), seedAngle: value(.seedAngle, $0.seedAngle))
            }
            return .hole(try HoleParameters(frame: p.frame,
                center: Point2(value(.centerX, p.center.x), value(.centerY, p.center.y)),
                diameter: value(.diameter, p.diameter), depth: depth, entrance: entrance,
                pattern: p.pattern.map(resolvedPattern), pitchCircle: pitchCircle, placementOrigin: p.placementOrigin,
                omittedPositions: p.omittedPositions, drillPointAngle: p.drillPointAngle.map { value(.drillPointAngle, $0) },
                sketchCenters: p.sketchCenters, endOffset: p.endOffset.map { value(.endOffset, $0) },
                preset: p.preset, multipleTargets: p.multipleTargets, sketchDirection: p.sketchDirection).preservingLegacyPlacement(from: p))
        case .loft, .boolean, .importSTEP: return self
        }
    }
}
