import Foundation
import MacCadSketch

public enum ParameterKind: String, CaseIterable, Codable, Sendable {
    case length, angle, number
}

public struct ParameterValue: Equatable, Sendable {
    public let kind: ParameterKind
    public let value: Double
}

public struct MissingParameterBinding: LocalizedError, Equatable, Sendable {
    public let symbol: String
    public let parameterID: CADID

    public var errorDescription: String? {
        "The expression references the deleted parameter “\(symbol)”. Repair its link or replace the expression."
    }
}

public struct ParameterFormula: Codable, Equatable, Sendable {
    public let text: String
    public let lengthUnit: LengthUnit
    /// Nil denotes legacy or newly authored text. A saved map is authoritative.
    public let parameterBindings: [String: CADID]?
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
        parameterBindings = nil
    }

    private init(text: String, lengthUnit: LengthUnit, parameterBindings: [String: CADID]?) {
        self.text = text
        self.lengthUnit = lengthUnit
        self.parameterBindings = parameterBindings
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
        let adjusted = try Self(text + (delta < 0 ? " - " : " + ") + Self.decimalLiteral(abs(delta)) + suffix,
                                unit: lengthUnit, locale: Self.wireLocale)
        return Self(text: adjusted.text, lengthUnit: lengthUnit, parameterBindings: parameterBindings)
    }

    static func decimalLiteral(_ value: Double) -> String {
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

    public func evaluate(as kind: ParameterKind, parameters: [String: ParameterValue],
                         namesByID: [CADID: String]) throws -> Double {
        try evaluate(as: kind, resolve: resolution(parameters: parameters, namesByID: namesByID))
    }

    fileprivate func resolution(parameters: [String: ParameterValue], namesByID: [CADID: String]?) -> (String) throws -> ParameterValue {
        guard let namesByID else { return parameters.resolve }
        return { symbol in
            try parameters.resolve(resolvingParameterName(symbol, namesByID: namesByID))
        }
    }

    /// The named parameters referenced by the authored expression.
    public func references() throws -> Set<String> {
        Set(try Dimensions.parameterReferences(in: text, locale: Self.wireLocale).map { String(text[$0]) })
    }

    public func bindingParameters(to names: [String: CADID]) throws -> Self {
        guard parameterBindings == nil else { return self }
        let symbols = try references()
        guard !symbols.isEmpty else { return self }
        return Self(text: text, lengthUnit: lengthUnit, parameterBindings: names.filter { symbols.contains($0.key) })
    }

    public func resolvingParameterName(_ symbol: String, namesByID: [CADID: String]) throws -> String {
        guard let parameterBindings else { return symbol }
        guard let id = parameterBindings[symbol] else {
            throw SketchError.invalid("Unknown parameter “\(symbol)”.")
        }
        guard let currentName = namesByID[id] else {
            throw MissingParameterBinding(symbol: symbol, parameterID: id)
        }
        return currentName
    }

    var withoutParameterBindings: Self { Self(text: text, lengthUnit: lengthUnit, parameterBindings: nil) }

    fileprivate static func composing(_ text: String, unit: LengthUnit, sources: [Self]) throws -> Self {
        let formula = try Self(text, unit: unit, locale: wireLocale)
        guard sources.contains(where: { $0.parameterBindings != nil }) else { return formula }
        var bindings: [String: CADID] = [:], seen: Set<String> = []
        for source in sources {
            for symbol in try source.references() {
                let id = source.parameterBindings?[symbol]
                guard seen.insert(symbol).inserted || bindings[symbol] == id else {
                    throw SketchError.invalid("The expression would combine different links for “\(symbol)”.")
                }
                bindings[symbol] = id
            }
        }
        let references = try formula.references()
        guard !references.isEmpty else { return formula }
        return Self(text: formula.text, lengthUnit: unit, parameterBindings: bindings.filter { references.contains($0.key) })
    }

    func renamingReference(_ oldName: String, to newName: String) throws -> Self {
        try remappingReferences([oldName: newName])
    }

    func remappingParameterNames(_ namesByID: [CADID: String], legacyNames: [String: String]) throws -> Self {
        guard let parameterBindings else { return try remappingReferences(legacyNames) }
        let names = parameterBindings.compactMapValues { namesByID[$0] }
        return try remappingReferences(names)
    }

    /// Replaces symbols in the original token ranges so swaps and overlapping
    /// names are resolved together.
    public func remappingReferences(_ names: [String: String], parameterIDs: [CADID: CADID] = [:]) throws -> Self {
        let changes = names.filter { $0.key != $0.value }
        guard changes.keys.contains(where: text.contains) || (!parameterIDs.isEmpty && parameterBindings != nil) else { return self }
        var rewritten = "", start = text.startIndex, bindings: [String: CADID] = [:]
        var tokens: Set<String> = []
        for range in try Dimensions.parameterReferences(in: text, locale: Self.wireLocale) {
            let symbol = String(text[range]), replacement = changes[symbol] ?? symbol
            if let originals = parameterBindings {
                let id = originals[symbol].map { parameterIDs[$0] ?? $0 }
                guard tokens.insert(replacement).inserted || bindings[replacement] == id else {
                    throw SketchError.invalid("Renaming “\(symbol)” to “\(replacement)” would merge different parameter links in one expression.")
                }
                bindings[replacement] = id
            }
            rewritten.append(contentsOf: text[start..<range.lowerBound])
            rewritten.append(replacement)
            start = range.upperBound
        }
        guard start != text.startIndex else { return self }
        rewritten.append(contentsOf: text[start...])
        let result = try Self(rewritten, unit: lengthUnit, locale: Self.wireLocale)
        return Self(text: result.text, lengthUnit: lengthUnit, parameterBindings: parameterBindings == nil ? nil : bindings)
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["text", "lengthUnit", "parameterBindings"])
        text = try object.get("text"); lengthUnit = try object.get("lengthUnit")
        parameterBindings = try object.getPresent("parameterBindings")
        guard (1...4096).contains(text.utf8.count), text == Dimensions.canonicalFormula(text, locale: Self.wireLocale) else {
            throw SketchError.invalid("Invalid saved parameter expression.")
        }
        if let parameterBindings {
            let symbols = try references()
            guard !symbols.isEmpty, parameterBindings.count <= 128, Set(parameterBindings.keys).isSubset(of: symbols) else {
                throw SketchError.invalid("A saved expression contains unexpected parameter bindings.")
            }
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
            // Finish nested formulas before evaluating this one, so a chain
            // of parameters cannot multiply the parser's nesting depth.
            for symbol in try source.formula.references().sorted() { _ = try resolve(symbol) }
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
        let namesByID = parameterNamesByID
        func referencedNames(in formula: ParameterFormula) throws -> Set<String> {
            let symbols = try formula.references()
            guard let bindings = formula.parameterBindings else { return symbols }
            return Set(symbols.compactMap { bindings[$0].flatMap { namesByID[$0] } })
        }
        var upstream: [String: Set<String>] = [:]
        for definition in definitions { upstream[definition.name] = try referencedNames(in: definition.formula) }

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
            for expression in feature.expressions { references.formUnion(try referencedNames(in: expression.formula)) }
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
            for parameter in try includingSources(referencedNames(in: formula)) where upstream[parameter] != nil {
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
    case columns, rows, columnSpacing, rowSpacing, gridAngle
    case instances, centerX, centerY, sweep

    public static let rectangularFields: [Self] = [.columns, .rows, .columnSpacing, .rowSpacing, .gridAngle]
    public static let circularFields: [Self] = [.instances, .centerX, .centerY, .sweep]

    public var parameterKind: ParameterKind {
        switch self {
        case .columns, .rows, .instances: .number
        case .columnSpacing, .rowSpacing, .centerX, .centerY: .length
        case .sweep, .gridAngle: .angle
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
                           parameters: [String: ParameterValue],
                           parameterIdentities: [String: CADID]? = nil) throws -> [SketchDimensionField: ParameterFormula] {
        guard !originals.isEmpty else { return originals }
        let namesByID = dependencyNames(for: parameterIdentities)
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
                        let linked = try parameterIdentities.map { try formula.bindingParameters(to: $0) } ?? formula
                        let reflected = try ParameterFormula.composing("360 deg - (\(formula.text))", unit: formula.lengthUnit, sources: [linked])
                        _ = try reflected.evaluate(as: .angle, resolve: reflected.resolution(parameters: parameters, namesByID: namesByID))
                        copied[.scalar(destination)] = reflected
                    } catch { throw formulaError(error, for: constraint) }
                } else { copied[.scalar(destination)] = formula }
            case .point(let point):
                let inputs = (0..<2).map { originals[.coordinate(constraint.id, $0)] }
                guard inputs.contains(where: { $0 != nil }) else { continue }
                do {
                    let formulas = try transformedCoordinateFormulas(inputs, point: point, x: reflectionX, y: reflectionY,
                                                                     translation: translation, parameters: parameters,
                                                                     parameterIdentities: parameterIdentities)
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
                                       parameters: [String: ParameterValue],
                                       parameterIdentities: [String: CADID]? = nil) throws -> [SketchDimensionField: ParameterFormula] {
        guard let rotation, !originals.isEmpty else { return originals }
        return try transportingFixedPointFormulas(originals, from: source, parameters: parameters,
                                                   parameterIdentities: parameterIdentities,
                                                   x: rotation.x, y: rotation.y, translation: rotation.translation, action: "rotating")
    }

    func transportingScaleFormulas(_ originals: [SketchDimensionField: ParameterFormula], from source: SketchDraft,
                                    parameters: [String: ParameterValue],
                                    parameterIdentities: [String: CADID]? = nil) throws -> [SketchDimensionField: ParameterFormula] {
        guard let scale, !originals.isEmpty else { return originals }
        let factor = scale.factor
        let namesByID = dependencyNames(for: parameterIdentities)
        var result = try transportingFixedPointFormulas(originals, from: source, parameters: parameters,
                                                         parameterIdentities: parameterIdentities,
                                                         x: Point2(factor, 0), y: Point2(0, factor),
                                                         translation: scale.translation, action: "scaling")
        for constraint in source.constraints where scaledLinearConstraints.contains(constraint.id) {
            let field = SketchDimensionField.scalar(constraint.id)
            guard let original = originals[field] else { continue }
            do {
                let linked = try parameterIdentities.map { try original.bindingParameters(to: $0) } ?? original
                let scaled = try ParameterFormula.composing("\(factor) * (\(original.text))", unit: original.lengthUnit, sources: [linked])
                _ = try scaled.evaluate(as: .length, resolve: scaled.resolution(parameters: parameters, namesByID: namesByID))
                result[field] = scaled
            } catch {
                throw ModelInputError("Cannot preserve the \(constraint.kind.title.lowercased()) formula while scaling. \(error.localizedDescription)",
                                      fields: .sketchDimension(field))
            }
        }
        return result
    }

    private func transportingFixedPointFormulas(_ originals: [SketchDimensionField: ParameterFormula], from source: SketchDraft,
                                                parameters: [String: ParameterValue], parameterIdentities: [String: CADID]?, x: Point2, y: Point2,
                                                translation: Point2, action: String) throws -> [SketchDimensionField: ParameterFormula] {
        var result = originals
        for constraint in source.constraints where translatedFixedConstraints.contains(constraint.id) {
            guard case .point(let point) = constraint.value else { continue }
            let fields = (0..<2).map { SketchDimensionField.coordinate(constraint.id, $0) }
            let inputs = fields.map { originals[$0] }
            guard inputs.contains(where: { $0 != nil }) else { continue }
            do {
                let formulas = try transformedCoordinateFormulas(inputs, point: point, x: x, y: y,
                                                                 translation: translation, parameters: parameters,
                                                                 parameterIdentities: parameterIdentities)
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
                                           parameters: [String: ParameterValue], parameterIdentities: [String: CADID]?) throws -> [ParameterFormula?] {
    let locale = ParameterFormula.wireLocale
    let namesByID = dependencyNames(for: parameterIdentities)
    let explicitInputs = try inputs.map { formula in
        try formula.map {
            try Dimensions.explicitLengthFormula($0.text, unit: $0.lengthUnit, locale: locale,
                                                 resolve: $0.resolution(parameters: parameters, namesByID: namesByID))
        }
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
        let sources = try linked.compactMap { inputs[$0] }.map { formula in
            try parameterIdentities.map { try formula.bindingParameters(to: $0) } ?? formula
        }
        let formula = try ParameterFormula.composing(combinedCoordinate(terms, constant: constant), unit: .mm, sources: sources)
        _ = try formula.evaluate(as: .length, resolve: formula.resolution(parameters: parameters, namesByID: namesByID))
        return formula
    }
}

private func dependencyNames(for identities: [String: CADID]?) -> [CADID: String]? {
    identities.map { Dictionary($0.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first }) }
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
                           parameters: [String: ParameterValue],
                           parameterIdentities: [String: CADID]? = nil) throws -> [SketchDimensionField: ParameterFormula] {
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
        let namesByID = dependencyNames(for: parameterIdentities)
        func matchingFormula(_ field: SketchDimensionField, value: Double) throws -> ParameterFormula? {
            guard let formula = originals[field],
                  abs(try formula.evaluate(as: .length, resolve: formula.resolution(parameters: parameters, namesByID: namesByID))
                      - value) <= SketchSolver.linearTolerance else { return nil }
            return formula
        }
        func lengthText(_ formula: ParameterFormula?, or millimeters: Double) throws -> String {
            guard let formula else { return "\(millimeters) mm" }
            return try Dimensions.explicitLengthFormula(formula.text, unit: formula.lengthUnit, locale: locale,
                                                        resolve: formula.resolution(parameters: parameters, namesByID: namesByID))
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
            let sources = try [sourceRadiusFormula, namedDistance].compactMap { $0 }.map { formula in
                try parameterIdentities.map { try formula.bindingParameters(to: $0) } ?? formula
            }
            let formula = try ParameterFormula.composing("(\(originalRadius)) \(outward ? "+" : "-") (\(difference))", unit: .mm, sources: sources)
            guard abs(try formula.evaluate(as: .length, resolve: formula.resolution(parameters: parameters, namesByID: namesByID))
                      - copiedRadius) <= SketchSolver.linearTolerance else {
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
            case .rectangular: [(.columns, .number), (.rows, .number), (.columnSpacing, .length), (.rowSpacing, .length), (.gridAngle, .angle)]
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
        case .pathPattern(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [(.instances, .number)]
            if p.pitch != nil { fields.append((.pathDistance, .length)) }
            if p.endPitch != nil { fields.append((.pathEndPitch, .length)) }
            return fields
        case .bodyPattern(let p):
            var fields = patternFields(p.pattern)
            if p.axialStep != nil { fields.append((.axialStep, .length)) }
            return fields
        case .repeatFeature(let p):
            let count = (p.countField, ParameterKind.number)
            return p.arrangement == .circular ? patternFields(p.cutPattern) : [count, (p.spacingField, .length), (.gridAngle, .angle)]
        case .bodyScale(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [(.amount, .number)]
            if case .custom? = p.pivot { fields += (0..<3).map { (.pivot($0), .length) } }
            return fields
        case .revolve(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [(.amount, .angle)]
            if p.reverseAngle != nil { fields.append((.reverseAngle, .angle)) }
            if p.thinWallThickness != nil { fields.append((.thinWallThickness, .length)) }
            return fields + patternFields(p.pattern)
        case .draft: return [(.amount, .angle)]
        case .thread(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = p.size == nil ? [(.threadDiameter, .length), (.threadPitch, .length)] : []
            fields.append((.threadLength, .length))
            if p.usesAdvancedGeometry { fields.append((.threadStartOffset, .length)) }
            return fields
        case .sheetMetal(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [
                (.amount, .length), (.sheetWidth, .length), (.sheetRadius, .length), (.sheetKFactor, .number)
            ]
            fields += p.runs.indices.map { (.sheetRun($0), .length) }
            fields += p.bendDegrees.indices.map { (.sheetBend($0), .angle) }
            for (i, length) in p.bendDeductions.enumerated() where length != nil {
                fields.append((.sheetBendDeduction(i), .length))
            }
            for (i, length) in p.bendAllowances.enumerated() where length != nil {
                fields.append((.sheetBendAllowance(i), .length))
            }
            for (i, factor) in p.bendKFactors.enumerated() where factor != nil {
                fields.append((.sheetBendKFactor(i), .number))
            }
            for (i, radius) in p.bendRadii.enumerated() where radius != nil {
                fields.append((.sheetBendRadius(i), .length))
            }
            for punch in p.punchSeeds {
                if punch.ring != nil {
                    fields += [(.punchCenterAlong(punch.id), .length), (.punchCenterAcross(punch.id), .length),
                               (.punchSweep(punch.id), .angle)]
                }
                if punch.kind != .round { fields.append((.punchRotation(punch.id), .angle)) }
                if punch.grid?.alongPitch != nil { fields.append((.punchAlongPitch(punch.id), .length)) }
                if punch.grid != nil { fields.append((.punchGridAngle(punch.id), .angle)) }
                if punch.grid?.rowOffset != nil { fields.append((.punchRowOffset(punch.id), .length)) }
                if punch.grid?.acrossPitch != nil { fields.append((.punchAcrossPitch(punch.id), .length)) }
                fields += [(.punchAlong(punch.id), .length), (.punchAcross(punch.id), .length), (.punchDiameter(punch.id), .length)]
                if punch.centerDistance != nil { fields.append((.punchSpan(punch.id), .length)) }
                if punch.windowLength != nil { fields.append((.punchLength(punch.id), .length)) }
                if punch.windowWidth != nil { fields.append((.punchWidth(punch.id), .length)) }
            }
            return fields
        case .helicalCoil(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [
                (.coilDiameter, .length), (.coilWire, .length), (.coilPitch, .length),
                (.coilTurns, .number), (.coilPhase, .angle)
            ]
            if p.wallThickness != nil { fields.append((.coilWall, .length)) }
            if p.stripThickness != nil { fields.append((.coilStripThickness, .length)) }
            if p.endMeanDiameter != nil { fields.append((.coilEndDiameter, .length)) }
            if p.endPitch != nil { fields.append((.coilEndPitch, .length)) }
            return fields
        case .gearRack:
            return [(.gearTeeth, .number), (.gearModule, .length), (.amount, .length),
                    (.rackBase, .length), (.gearThinning, .length), (.rackTravel, .length), (.gearPressure, .angle),
                    (.rackLeftExtension, .length), (.rackRightExtension, .length), (.gearHelix, .angle)]
        case .spurGear(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [
                (.gearTeeth, .number), (.gearModule, .length), (.amount, .length),
                (p.isInternal ? .gearRim : .gearBore, .length), (.gearThinning, .length), (.gearPhase, .angle),
                (.gearPressure, .angle)
            ]
            if !p.isInternal { fields.append((.gearProfileShift, .number)) }
            if p.spokes != nil {
                fields += [(.gearSpokeCount, .number), (.gearSpokeWidth, .length), (.gearSpokeInner, .length),
                           (.gearSpokeOuter, .length), (.gearSpokeRadius, .length), (.gearSpokeAngle, .angle)]
            }
            if p.hub != nil {
                fields += [(.gearHubDiameter, .length), (.gearHubStart, .length), (.gearHubEnd, .length)]
            }
            if p.keyway != nil {
                fields += [(.gearKeyWidth, .length), (.gearKeyDepth, .length), (.gearKeyAngle, .angle)]
            }
            fields.append((.gearHelix, .angle))
            return fields
        case .socketHeadFastener(let p):
            return p.seatAlignment == nil ? [(.amount, .length)] :
                [(.amount, .length), (.alignmentGap, .length), (.alignmentTwist, .angle)]
        case .leadScrew: return [(.threadDiameter, .length), (.threadPitch, .length), (.threadLength, .length), (.leadStarts, .number)]
        case .matchingNut: return [(.threadLength, .length), (.nutClearance, .length)]
        case .sweep(let p): return p.wallThickness == nil ? [] : [(.amount, .length)]
        case .loftOnBody(let p): return p.wallThickness == nil ? [] : [(.amount, .length)]
        case .fillet, .chamfer, .bodyMirror, .bodySplit, .hollowLoft: return [(.amount, .length)]
        case .variableFillet(let p):
            var fields: [(ModelInputError.Field, ParameterKind)] = [(.amount, .length), (.filletEndRadius, .length)]
            for index in p.stations.indices {
                fields.append((.filletRadius(at: index), .length))
                fields.append((.filletPercent(at: index), .number))
            }
            return fields
        case .twoDistanceChamfer: return [(.amount, .length), (.otherChamferDistance, .length)]
        case .distanceAngleChamfer: return [(.amount, .length), (.chamferAngle, .angle)]
        case .shell(let p):
            if p.outwardThickness != nil { return [(.amount, .length), (.outwardThickness, .length)] }
            var fields: [(ModelInputError.Field, ParameterKind)] = [(.amount, .length)]
            if p.floorThickness != nil { fields.append((.floorThickness, .length)) }
            if let mounts = p.mounts {
                if mounts.columns > 1 { fields.append((.columnSpacing, .length)) }
                if mounts.rows > 1 { fields.append((.rowSpacing, .length)) }
            }
            return fields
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
            if p.preset?.kind != .socketHeadClearance {
                switch p.entrance {
                case .standard: break
                case .counterbore: fields += [(.entranceDiameter, .length), (.entranceDepth, .length)]
                case .countersink: fields += [(.entranceDiameter, .length), (.entranceAngle, .angle)]
                }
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
        case .spatial(.surface(let panel)):
            guard let cage = panel.cage else { return [] }
            return cage.poles.indices.flatMap { i in
                (0..<3).map { (ModelInputError.Field.stationCoordinate(i+1, $0), ParameterKind.length) }
            }
        case .spatial(.path(let path)):
            return path.stations.indices.flatMap { i in
                (0..<3).map { (ModelInputError.Field.stationCoordinate(i+1, $0), ParameterKind.length) }
            }
        case .spatial, .loft, .boolean, .importSTEP, .pointPattern, .localFace: return []
        }
    }

    func resolving(_ expressions: [FeatureExpression], parameters: [String: ParameterValue],
                   namesByID: [CADID: String]? = nil) throws -> Self {
        guard !expressions.isEmpty else { return self }
        let kinds = Dictionary(expressionFields, uniquingKeysWith: { first, _ in first })
        var values: [ModelInputError.Field: Double] = [:]
        for expression in expressions {
            let field = expression.field
            guard values[field] == nil, let kind = kinds[field] else {
                throw ModelInputError("An expression refers to an unavailable or repeated dimension.", fields: field)
            }
            do {
                values[field] = try expression.formula.evaluate(as: kind,
                    resolve: expression.formula.resolution(parameters: parameters, namesByID: namesByID))
            }
            catch let link as MissingParameterBinding { throw link }
            catch { throw ModelInputError(error.localizedDescription, fields: field) }
        }
        func value(_ field: ModelInputError.Field, _ fallback: Double) -> Double { values[field] ?? fallback }
        func resolvedAlignment(_ alignment: RigidTransform.FaceAlignment) throws -> RigidTransform.FaceAlignment {
            try .init(gap: value(.alignmentGap, alignment.gap), twist: value(.alignmentTwist, alignment.twist),
                      normalRelation: alignment.normalRelation, referenceKind: alignment.referenceKind)
        }
        func resolveOptional(_ current: Double?, _ field: ModelInputError.Field, validate: (Double) throws -> Void) throws -> Double? {
            guard let current else { return nil }
            let resolved = value(field, current)
            try validate(resolved)
            return resolved
        }
        func count(_ field: ModelInputError.Field, _ fallback: Int, message: String = "A pattern count must give a whole number.") throws -> Int {
            guard let result = values[field] else { return fallback }
            guard let integer = Dimensions.wholeCount(result) else {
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
                    rowSpacing: rows == 1 ? 0 : value(.rowSpacing, p.rows == 1 ? 15 : p.rowSpacing),
                    angle: value(.gridAngle, p.angle)))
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
                    rowSpacing: value(field(.rowSpacing), pattern.rowSpacing),
                    angle: value(field(.gridAngle), pattern.angle))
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
        case .pathPattern(let p):
            return .pathPattern(try BodyPathPatternParameters(entity: p.entity, count: count(.instances, p.count),
                                                              reverse: p.reverse, keepOrientation: p.keepOrientation,
                                                              result: p.result, omittedInstances: p.omittedInstances,
                                                              continuation: p.continuation,
                                                              pitch: p.pitch.map { value(.pathDistance, $0) },
                                                              endPitch: p.endPitch.map { value(.pathEndPitch, $0) }))
        case .bodyPattern(let p):
            let pattern = try resolvedPattern(p.pattern)
            let step = p.axialStep.map { value(.axialStep, $0) }
            if let plane = p.plane { return .bodyPattern(try BodyPatternParameters(plane: plane, pattern: pattern, result: p.result, keepOrientation: p.keepOrientation, axialStep: step, omittedPositions: p.omittedPositions)) }
            guard let frame = p.faceFrame else { throw SketchError.invalid("The body pattern plane is missing.") }
            return .bodyPattern(try BodyPatternParameters(faceFrame: frame, pattern: pattern, result: p.result, keepOrientation: p.keepOrientation, axialStep: step, omittedPositions: p.omittedPositions))
        case .repeatFeature(let p):
            return .repeatFeature(try FeatureRepeatParameters(mode: p.mode, arrangement: p.arrangement,
                count: count(p.countField, p.count), spacing: value(p.spacingField, p.spacing),
                center: Point2(value(.patternCenterX, p.center.x), value(.patternCenterY, p.center.y)),
                sweep: value(.sweep, p.sweep), gridAngle: value(.gridAngle, p.gridAngle)))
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
            var mounts = p.mounts
            if let source = p.mounts {
                mounts?.pitchX = value(.columnSpacing, source.pitchX)
                mounts?.pitchY = value(.rowSpacing, source.pitchY)
            }
            return .shell(try ShellParameters(thickness: value(.amount, p.thickness),
                                              floorThickness: p.floorThickness.map { value(.floorThickness, $0) }, method: p.method,
                                              outwardThickness: p.outwardThickness.map { value(.outwardThickness, $0) }, mounts: mounts))
        case .draft(let p): return .draft(try DraftParameters(angle: value(.amount, p.angle)))
        case .thread(let p):
            return .thread(try ThreadParameters(nominalDiameter: value(.threadDiameter, p.nominalDiameter),
                                                pitch: value(.threadPitch, p.pitch), length: value(.threadLength, p.length),
                                                size: p.size, hand: p.hand,
                                                startOffset: p.startOffset.map { value(.threadStartOffset, $0) }))
        case .sheetMetal(let p):
            let runs = p.runDimensions.indices.map { value(.sheetRun($0), p.runDimensions[$0]) }
            let bends = p.bendDegrees.indices.map { index in
                values[.sheetBend(index)].map { $0 * (180 / .pi) } ?? p.bendDegrees[index]
            }
            let punches = p.punchSeeds.map { punch in
                SheetMetalParameters.Punch(id: punch.id, run: punch.run,
                                           along: value(.punchAlong(punch.id), punch.along),
                                           across: value(.punchAcross(punch.id), punch.across),
                                           diameter: value(.punchDiameter(punch.id), punch.diameter), kind: punch.kind,
                                           centerDistance: punch.centerDistance.map { value(.punchSpan(punch.id), $0) },
                                           windowLength: punch.windowLength.map { value(.punchLength(punch.id), $0) },
                                           windowWidth: punch.windowWidth.map { value(.punchWidth(punch.id), $0) },
                                           grid: punch.grid.map { grid in
                                               .init(columns: grid.columns, rows: grid.rows,
                                                     alongPitch: grid.alongPitch.map { value(.punchAlongPitch(punch.id), $0) },
                                                     acrossPitch: grid.acrossPitch.map { value(.punchAcrossPitch(punch.id), $0) },
                                                     rowOffset: grid.rowOffset.map { value(.punchRowOffset(punch.id), $0) },
                                                     angleDegrees: values[.punchGridAngle(punch.id)].map { $0 * (180 / .pi) } ?? grid.angle)
                                           }, ring: punch.ring.map { ring in
                                               .init(count: ring.count,
                                                     centerAlong: value(.punchCenterAlong(punch.id), ring.centerAlong),
                                                     centerAcross: value(.punchCenterAcross(punch.id), ring.centerAcross),
                                                     sweepDegrees: values[.punchSweep(punch.id)].map { $0 * (180 / .pi) } ?? ring.sweep,
                                                     rotateCopies: ring.rotateCopies == true)
                                           }, rotationDegrees: values[.punchRotation(punch.id)].map { $0 * (180 / .pi) } ?? punch.degrees,
                                           skippedPositions: punch.skippedPositions, alongFrom: punch.alongReference,
                                           acrossFrom: punch.acrossReference)
            }
            let deductions = p.bendDeductions.enumerated().map { i, length in
                length.map { value(.sheetBendDeduction(i), $0) }
            }
            let allowances = p.bendAllowances.enumerated().map { i, length in
                length.map { value(.sheetBendAllowance(i), $0) }
            }
            let factors = p.bendKFactors.enumerated().map { i, factor in
                factor.map { value(.sheetBendKFactor(i), $0) }
            }
            let radii = p.bendRadii.enumerated().map { i, radius in
                radius.map { value(.sheetBendRadius(i), $0) }
            }
            return .sheetMetal(try SheetMetalParameters(width: value(.sheetWidth, p.width), thickness: value(.amount, p.thickness),
                                                        insideRadius: value(.sheetRadius, p.insideRadius),
                                                        kFactor: value(.sheetKFactor, p.kFactor), runs: runs,
                                                        bendDegrees: bends, flat: p.flat, punches: punches, bendRadii: radii,
                                                        bendKFactors: factors, bendAllowances: allowances,
                                                        bendDeductions: deductions, runBasis: p.runBasis, flanges: p.flanges))
        case .helicalCoil(let p):
            return .helicalCoil(try HelicalCoilParameters(meanDiameter: value(.coilDiameter, p.meanDiameter),
                                                         wireDiameter: value(.coilWire, p.wireDiameter),
                                                         pitch: value(.coilPitch, p.pitch), turns: value(.coilTurns, p.turns),
                                                         hand: p.hand, phase: value(.coilPhase, p.phase),
                                                         wallThickness: p.wallThickness.map { value(.coilWall, $0) },
                                                         endMeanDiameter: p.endMeanDiameter.map { value(.coilEndDiameter, $0) },
                                                         endPitch: p.endPitch.map { value(.coilEndPitch, $0) },
                                                         stripThickness: p.stripThickness.map { value(.coilStripThickness, $0) }))
        case .gearRack(let p):
            let teeth = try count(.gearTeeth, p.teeth, message: "Enter a whole number of teeth.")
            return .gearRack(try GearRackParameters(teeth: teeth, module: value(.gearModule, p.module),
                                                    faceWidth: value(.amount, p.faceWidth), baseThickness: value(.rackBase, p.baseThickness),
                                                    toothThinning: value(.gearThinning, p.toothThinning),
                                                    travel: value(.rackTravel, p.travel),
                                                    pressureAngleRadians: value(.gearPressure, p.pressureAngleRadians),
                                                    leftExtension: value(.rackLeftExtension, p.leftExtension),
                                                    rightExtension: value(.rackRightExtension, p.rightExtension),
                                                    helixAngle: value(.gearHelix, p.helixAngle), herringbone: p.herringbone))
        case .spurGear(let p):
            let teeth = try count(.gearTeeth, p.teeth, message: "Enter a whole number of teeth.")
            let spokes = try p.spokes.map {
                try SpurGearParameters.Spokes(count: count(.gearSpokeCount, $0.count, message: "Enter a whole number of spokes."),
                                              width: value(.gearSpokeWidth, $0.width), innerDiameter: value(.gearSpokeInner, $0.innerDiameter),
                                              outerDiameter: value(.gearSpokeOuter, $0.outerDiameter), cornerRadius: value(.gearSpokeRadius, $0.cornerRadius),
                                              angle: value(.gearSpokeAngle, $0.angle))
            }
            let hub = p.hub.map {
                SpurGearParameters.Hub(diameter: value(.gearHubDiameter, $0.diameter), start: value(.gearHubStart, $0.start),
                                       end: value(.gearHubEnd, $0.end))
            }
            let keyway = p.keyway.map {
                SpurGearParameters.Keyway(width: value(.gearKeyWidth, $0.width), depth: value(.gearKeyDepth, $0.depth),
                                          angle: value(.gearKeyAngle, $0.angle))
            }
            return .spurGear(try SpurGearParameters(teeth: teeth, module: value(.gearModule, p.module),
                                                     faceWidth: value(.amount, p.faceWidth), boreDiameter: value(.gearBore, p.boreDiameter),
                                                     toothThinning: value(.gearThinning, p.toothThinning),
                                                     phase: value(.gearPhase, p.phase),
                                                     rimThickness: p.rimThickness.map { value(.gearRim, $0) },
                                                     pressureAngleRadians: value(.gearPressure, p.pressureAngleRadians),
                                                     profileShift: value(.gearProfileShift, p.profileShift),
                                                     helixAngle: value(.gearHelix, p.helixAngle), herringbone: p.herringbone,
                                                     keyway: keyway, hub: hub, spokes: spokes,
                                                     bevelMateTeeth: p.bevelMateTeeth, wormStarts: p.wormStarts))
        case .socketHeadFastener(let p):
            return .socketHeadFastener(try SocketHeadFastenerParameters(size: p.size, length: value(.amount, p.length),
                                                                        seatAlignment: p.seatAlignment.map(resolvedAlignment)))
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
                                              closesAtStation: p.closesAtStation, wallPlacement: p.wallPlacement))
        case .revolve(var p):
            p.angle = value(.amount, p.angle)
            p.thinWallThickness = try resolveOptional(p.thinWallThickness, .thinWallThickness, validate: ExtrudeParameters.validateThinWallThickness)
            p.reverseAngle = p.reverseAngle.map { value(.reverseAngle, $0) }
            _ = try RevolveParameters.angularLimits(angle: p.angle, symmetric: p.symmetric, reverseAngle: p.reverseAngle)
            p.pattern = try p.pattern.map(resolvedPattern)
            return .revolve(p)
        case .fillet(let p): return .fillet(try length(p))
        case .variableFillet(let p):
            return .variableFillet(try .init(startRadius: value(.amount, p.startRadius), endRadius: value(.filletEndRadius, p.endRadius),
                                             startVertexKey: p.startVertexKey, endVertexKey: p.endVertexKey,
                                             stations: p.stations.enumerated().map { i, point in
                                                 .init(radius: value(.filletRadius(at: i), point.radius),
                                                       percent: value(.filletPercent(at: i), point.percent))
                                             }))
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
                return .transform(.init(faceAlignment: try resolvedAlignment(alignment)))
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
        case .spatial(.surface(var panel)):
            guard var cage = panel.cage else { return self }
            for (field, coordinate) in values {
                if case .stationCoordinate(let station, let axis) = field {
                    cage.poles[station - 1][axis] = coordinate
                }
            }
            panel.cage = cage
            try panel.validate()
            return .spatial(.surface(panel))
        case .spatial(.path(var path)):
            for i in path.stations.indices {
                for axis in 0..<3 {
                    path.stations[i].point[axis] = value(.stationCoordinate(i+1, axis), path.stations[i].point[axis])
                }
            }
            return .spatial(.path(path))
        case .spatial, .loft, .boolean, .importSTEP, .pointPattern, .localFace: return self
        }
    }
}
