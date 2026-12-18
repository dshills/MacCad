import MacCadSketch

/// Document values and repairable missing links for a single authored manifest.
public struct DocumentParameterResolution: Sendable {
    public let values: [String: ParameterValue]
    public let missingByName: [String: MissingParameterBinding]

    public func value(for name: String) throws -> ParameterValue {
        if let issue = missingByName[name] { throw issue }
        guard let value = values[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
        return value
    }

    func evaluate(_ formula: ParameterFormula, as kind: ParameterKind, namesByID: [CADID: String]) throws -> Double {
        try formula.evaluate(as: kind) { symbol in
            try value(for: formula.resolvingParameterName(symbol, namesByID: namesByID))
        }
    }
}

extension PartManifest {
    public func parameterResolution() throws -> DocumentParameterResolution {
        let definitions = parameters ?? []
        guard definitions.count <= 128 else { throw SketchError.invalid("A document can have up to 128 named parameters.") }
        var sources: [String: DocumentParameter] = [:]
        for parameter in definitions {
            try DocumentParameter.validateName(parameter.name)
            guard sources.updateValue(parameter, forKey: parameter.name) == nil else {
                throw SketchError.invalid("A parameter named “\(parameter.name)” already exists.")
            }
        }
        let namesByID = parameterNamesByID
        var values: [String: ParameterValue] = [:], missing: [String: MissingParameterBinding] = [:]
        var path: [String] = []
        func resolve(_ name: String) throws -> ParameterValue {
            if let value = values[name] { return value }
            if let issue = missing[name] { throw issue }
            guard let source = sources[name] else { throw SketchError.invalid("Unknown parameter “\(name)”.") }
            if let start = path.firstIndex(of: name) {
                throw SketchError.invalid("Parameter cycle: \((path[start...] + [name]).joined(separator: " → ")).")
            }
            path.append(name)
            defer { path.removeLast() }
            let formula = source.formula
            var missingDependency: MissingParameterBinding?
            // Scan the complete expression even when one saved parameter is lost.
            // Independent syntax errors, unknown identifiers, and cycles stay strict.
            for symbol in try formula.references().sorted() {
                do { _ = try resolve(formula.resolvingParameterName(symbol, namesByID: namesByID)) }
                catch let issue as MissingParameterBinding { missingDependency = missingDependency ?? issue }
            }
            if let missingDependency {
                missing[name] = missingDependency
                throw missingDependency
            }
            let value = ParameterValue(kind: source.kind, value: try formula.evaluate(as: source.kind) { symbol in
                try resolve(formula.resolvingParameterName(symbol, namesByID: namesByID))
            })
            values[name] = value
            return value
        }
        for definition in definitions {
            do { _ = try resolve(definition.name) }
            catch is MissingParameterBinding { continue }
        }
        return DocumentParameterResolution(values: values, missingByName: missing)
    }

    public func evaluateParameterFormula(_ formula: ParameterFormula, as kind: ParameterKind) throws -> Double {
        try parameterResolution().evaluate(formula, as: kind, namesByID: parameterNamesByID)
    }

    @discardableResult
    mutating func resolveParameters() throws -> [CADID: GeometryFailure] {
        try bindParameterReferences()
        let resolution = try parameterResolution(), names = parameterNamesByID
        flexibleComponents = try flexibleComponents?.map { try $0.resolved(using: resolution, names: names) }
        var blocked: [CADID: GeometryFailure] = [:]
        for index in features.indices where !features[index].expressions.isEmpty {
            let feature = features[index]
            do {
                let needsMissingCheck = !resolution.missingByName.isEmpty || feature.expressions.contains { expression in
                    expression.formula.parameterBindings?.values.contains { names[$0] == nil } == true
                }
                if needsMissingCheck, let failure = try unresolvedExpression(in: feature, using: resolution, namesByID: names) {
                    blocked[feature.id] = failure
                } else {
                    features[index].parameters = try feature.parameters.resolving(feature.expressions,
                                                                                    parameters: resolution.values,
                                                                                    namesByID: names)
                }
            } catch { throw SketchError.invalid("\(feature.name): \(error.localizedDescription)") }
        }
        return blocked
    }

    private func unresolvedExpression(in feature: Feature, using resolution: DocumentParameterResolution,
                                      namesByID: [CADID: String]) throws -> GeometryFailure? {
        let kinds = Dictionary(feature.parameters.expressionFields, uniquingKeysWith: { first, _ in first })
        var seen = Set<ModelInputError.Field>()
        var firstFailure: GeometryFailure?
        var available: [(ParameterFormula, ParameterKind)] = []
        for expression in feature.expressions {
            let field = expression.field
            guard let kind = kinds[field], seen.insert(field).inserted else {
                throw ModelInputError("An expression refers to an unavailable or repeated dimension.", fields: field)
            }
            let formula = expression.formula
            var missingDependency: MissingParameterBinding?
            for symbol in try formula.references().sorted() {
                do { _ = try resolution.value(for: formula.resolvingParameterName(symbol, namesByID: namesByID)) }
                catch let issue as MissingParameterBinding { missingDependency = missingDependency ?? issue }
            }
            if let missingDependency {
                firstFailure = firstFailure ?? GeometryFailure(.reference, missingDependency.localizedDescription, fields: field)
            } else { available.append((formula, kind)) }
        }
        if firstFailure != nil {
            for (formula, kind) in available { _ = try resolution.evaluate(formula, as: kind, namesByID: namesByID) }
        }
        return firstFailure
    }
}
