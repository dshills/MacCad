import Foundation
import MacCadSketch

/// A saved set of parameter expressions for an alternate model.
public struct ModelConfiguration: Codable, Equatable, Identifiable, Sendable {
    public struct Override: Codable, Equatable, Identifiable, Sendable {
        public let parameterID: CADID
        public let parameterName: String
        public let formula: ParameterFormula
        public var id: CADID { parameterID }

        private let bindings: [String: CADID]
        var dependencyBindings: [String: CADID] { bindings }
        var referencedParameterIDs: Set<CADID> { Set(bindings.values).union([parameterID]) }

        private enum CodingKeys: String, CodingKey {
            case parameterID = "parameterId"
            case parameterName, formula, bindings
        }

        init(parameter: DocumentParameter, formula: ParameterFormula, in manifest: PartManifest) throws {
            guard let id = manifest.parameterIdentity(named: parameter.name) else {
                throw SketchError.invalid("The parameter “\(parameter.name)” has no document identity.")
            }
            let linked = try formula.bindingParameters(to: manifest.parameterIDsByName)
            for symbol in try linked.references().sorted() {
                _ = try linked.resolvingParameterName(symbol, namesByID: manifest.parameterNamesByID)
            }
            try self.init(parameterID: id, parameterName: parameter.name, formula: linked,
                          bindings: linked.parameterBindings ?? [:])
        }

        private init(parameterID: CADID, parameterName: String, formula: ParameterFormula,
                     bindings: [String: CADID]) throws {
            try DocumentParameter.validateName(parameterName)
            guard bindings.count <= ModelConfiguration.maximumOverrides,
                  formula.parameterBindings.map({ $0 == bindings }) ?? true,
                  try Set(bindings.keys) == formula.references() else {
                throw SketchError.invalid("A configuration expression has missing or unexpected parameter bindings.")
            }
            for symbol in bindings.keys { try DocumentParameter.validateName(symbol) }
            self.parameterID = parameterID; self.parameterName = parameterName
            self.formula = formula.withoutParameterBindings; self.bindings = bindings
        }

        private static let allowedKeys: Set<String> = ["parameterId", "parameterName", "formula", "bindings"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(parameterID: o.get("parameterId"), parameterName: o.get("parameterName"),
                          formula: o.get("formula"), bindings: o.get("bindings"))
        }

        /// Presents the expression using current names for the original bound parameters.
        public func resolvedFormula(in manifest: PartManifest) throws -> ParameterFormula {
            var names: [String: String] = [:]
            for (savedName, id) in bindings.sorted(by: { $0.key < $1.key }) {
                guard let currentName = manifest.parameterName(for: id) else {
                    throw SketchError.invalid("The expression for “\(parameterName)” references the deleted parameter “\(savedName)”. Edit or recapture this configuration.")
                }
                names[savedName] = currentName
            }
            return try formula.remappingReferences(names).bindingParameters(to: manifest.parameterIDsByName)
        }
    }

    public static let maximumCount = 16
    public static let maximumNameLength = 80
    static let maximumOverrides = 128

    public let id: CADID
    public let name: String
    public let overrides: [Override]

    /// Optional columns are sparse, so older documents retain their original wire format.
    public struct Option: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable, CaseIterable { case feature, component, finish, density }
        public let kind: Kind
        public let target: CADID
        public let value: String
        public init(kind: Kind, target: CADID, value: String) {
            self.kind = kind; self.target = target; self.value = value
        }
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: ["kind", "target", "value"])
            try self.init(kind: o.get("kind"), target: o.get("target"), value: o.get("value"))
        }
        func validate() throws {
            switch kind {
            case .component, .feature:
                guard ["on", "off"].contains(value) else { throw SketchError.invalid("Choose on or off.") }
            case .finish:
                guard BodyAppearancePreset.allCases.contains(where: { $0.rawValue == value }) else {
                    throw SketchError.invalid("Choose a built-in body finish.")
                }
            case .density:
                guard let density = Double(value) else { throw SketchError.invalid("Enter density in kg/m³.") }
                try BodyRecord.validateDensity(density)
            }
        }
    }
    public let options: [Option]?
    public var choices: [Option] { options ?? [] }

    init(id: CADID, name: String, overrides: [Override], options: [Option] = []) throws {
        guard Self.isValidName(name) else {
            throw SketchError.invalid("Enter a configuration name from 1 to \(Self.maximumNameLength) characters.")
        }
        guard (1...Self.maximumOverrides).contains(overrides.count),
              Set(overrides.map(\.parameterID)).count == overrides.count else {
            throw SketchError.invalid("A configuration needs 1 to \(Self.maximumOverrides) distinct parameter expressions.")
        }
        guard options.count <= 128, Set(options.map { $0.kind.rawValue + $0.target.description }).count == options.count else {
            throw SketchError.invalid("Choose at most 128 distinct option columns.")
        }
        for option in options { try option.validate() }
        self.options = options.isEmpty ? nil : options
        self.id = id; self.name = name; self.overrides = overrides
    }

    private static let allowedKeys: Set<String> = ["id", "name", "overrides", "options"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(id: o.get("id"), name: o.get("name"), overrides: o.get("overrides"), options: o.get("options", default: []))
    }

    static func isValidName(_ name: String) -> Bool {
        (1...maximumNameLength).contains(name.unicodeScalars.count) && name == normalizedName(name)
    }

    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func nameKey(_ name: String) -> String {
        name.folding(options: .caseInsensitive, locale: ParameterFormula.wireLocale)
    }
}

/// Product options refer to parameter identities so a renamed dimension stays
/// bound and a deleted dimension cannot silently bind to an unrelated one.
public struct ConfigurationRule: Codable, Equatable, Sendable {
    public enum Relation: String, CaseIterable, Codable, Sendable {
        case lessThan, atMost, requires, excludes

        public var label: String {
            switch self {
            case .lessThan: "must be less than"
            case .atMost: "must not exceed"
            case .requires: "requires"
            case .excludes: "excludes"
            }
        }
        public var usesFlags: Bool { self == .requires || self == .excludes }
    }

    public let left, right: CADID
    public let relation: Relation

    public init(left: CADID, relation: Relation, right: CADID) throws {
        guard left != right else { throw SketchError.invalid("Choose two different parameters for each rule.") }
        self.left = left; self.relation = relation; self.right = right
    }

    private static let allowedKeys: Set<String> = ["left", "relation", "right"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(left: o.get("left"), relation: o.get("relation"), right: o.get("right"))
    }

    func validate(in manifest: PartManifest, values: [String: ParameterValue]? = nil) throws {
        guard let a = manifest.parameterName(for: left), let b = manifest.parameterName(for: right),
              let first = manifest.parameters?.first(where: { $0.name == a }),
              let second = manifest.parameters?.first(where: { $0.name == b }) else {
            throw SketchError.invalid("A compatibility rule refers to a deleted parameter. Repair it in Product Configurations.")
        }
        let rule = "\(a) \(relation.label) \(b)"
        guard first.kind == second.kind, !relation.usesFlags || first.kind == .number else {
            throw SketchError.invalid("Check “\(rule)”. Compare matching units or choose two Number options for requires and excludes.")
        }
        guard let values else { return }
        guard let x = values[a]?.value, let y = values[b]?.value else {
            throw SketchError.invalid("Resolve both parameters in “\(rule)”.")
        }
        let valid: Bool
        if relation.usesFlags {
            guard (x == 0 || x == 1), (y == 0 || y == 1) else {
                throw SketchError.invalid("“\(rule)” needs 0 (off) or 1 (on) for both options.")
            }
            valid = x == 0 || (relation == .requires ? y == 1 : y == 0)
        } else {
            valid = relation == .lessThan ? x < y : x <= y
        }
        guard valid else {
            let unit = first.kind == .length ? " mm" : first.kind == .angle ? " rad" : ""
            throw SketchError.invalid("Incompatible options. \(rule). Got \(x)\(unit) and \(y)\(unit).")
        }
    }
}

/// One design-table transaction can add and modify multiple product variants.
/// Each named input is resolved once to the existing stable parameter identity.
public struct DesignTableRow: Decodable, Sendable {
    public struct Cell: Decodable, Sendable {
        public let parameter: String
        public let formula: ParameterFormula
        public init(parameter: String, formula: ParameterFormula) { self.parameter = parameter; self.formula = formula }
    }
    public let configurationID: CADID?
    public let name: String
    public let values: [Cell]
    public let options: [ModelConfiguration.Option]?
    public init(configurationID: CADID?, name: String, values: [Cell], options: [ModelConfiguration.Option]?) {
        self.configurationID = configurationID; self.name = name; self.values = values; self.options = options
    }
}

extension PartManifest {
    public mutating func updateDesignTable(_ rows: [DesignTableRow]) throws {
        guard (1...ModelConfiguration.maximumCount).contains(rows.count) else {
            throw SketchError.invalid("Choose 1–16 design table rows.")
        }
        var next = self, changed = Set<CADID>()
        for row in rows {
            do {
                let id: CADID
                if let existing = row.configurationID { id = existing }
                else { id = try next.captureConfiguration(name: row.name).id }
                guard changed.insert(id).inserted else { throw SketchError.invalid("Use one row per configuration.") }
                var edits: [CADID: ParameterFormula] = [:]
                for cell in row.values {
                    guard let target = next.parameterIdentity(named: cell.parameter),
                          edits.updateValue(cell.formula, forKey: target) == nil else {
                        throw SketchError.invalid("Unknown or repeated parameter “\(cell.parameter)”.")
                    }
                }
                try next.editConfiguration(id, name: row.name, overriding: edits, options: row.options)
                var check = next
                try check.applyConfiguration(id)
                _ = try check.parameterValues()
            } catch { throw SketchError.invalid("“\(row.name)” — \(error.localizedDescription)") }
        }
        self = next
    }
}
