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

    /// Saved formulas are retained as independent fallbacks when a cell is
    /// unlinked. Linked cells resolve by identity against the current parent.
    public struct Family: Equatable, Codable, Sendable {
        public var parentID: CADID?
        public var inherited: [CADID]?
        public var partNumber: String?
        public var properties: [String:String]?
        public init(parentID: CADID? = nil, inherited: [CADID]? = nil, partNumber: String? = nil,
                    properties: [String:String]? = nil) {
            self.parentID = parentID; self.inherited = inherited
            self.partNumber = partNumber; self.properties = properties
        }

        func inheriting(only cells: Set<CADID>) -> Self {
            var copy = self
            let kept = inherited?.filter(cells.contains) ?? []
            copy.inherited = kept.isEmpty ? nil : kept
            return copy
        }

        func validate(_ overrides: [Override]) throws {
            let cells = inherited ?? []
            guard cells.isEmpty || parentID != nil, Set(cells).count == cells.count,
                  Set(cells).isSubset(of: overrides.map(\.id)) else {
                throw SketchError.invalid("Inherited cells need a parent and distinct captured parameters.")
            }
            func valid(_ s: String, _ size: Int) -> Bool {
                (1...size).contains(s.utf8.count) && s == s.trimmingCharacters(in:.whitespacesAndNewlines)
                    && s.rangeOfCharacter(from:.controlCharacters) == nil
            }
            guard partNumber.map({ valid($0,80) }) ?? true, (properties?.count ?? 0) <= 24,
                  properties?.allSatisfy({ valid($0.key,64) && valid($0.value,256) }) ?? true else {
                throw SketchError.invalid("Use a short part number and up to 24 nonempty single-line properties.")
            }
        }
    }
    public let family: Family?
    public var partNumber: String? { family?.partNumber }
    public var properties: [String:String]? { family?.properties }

    /// Optional columns are sparse, so older documents retain their original wire format.
    public struct Option: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable, CaseIterable { case feature, component, finish, density, jointPosition, patternCount, substitute }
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
                guard ["on", "off"].contains(value) || (value.hasPrefix("if:") && UUID(uuidString:String(value.dropFirst(3))) != nil)
                else { throw SketchError.invalid("Choose on, off or if: followed by a numeric flag's parameter ID.") }
            case .jointPosition:
                guard let v = Double(value), v.isFinite else { throw SketchError.invalid("Enter a finite mate position in mm or degrees.") }
            case .patternCount:
                guard let count = Int(value), count >= 2, count <= CutPattern.maximumInstances else {
                    throw SketchError.invalid("Enter a whole pattern count from 2 to \(CutPattern.maximumInstances).")
                }
            case .substitute:
                guard let id = UUID(uuidString:value), id.uuidString.lowercased() != target.description else {
                    throw SketchError.invalid("Choose a different pre-positioned alternative component.")
                }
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

    init(id: CADID, name: String, overrides: [Override], options: [Option] = [], family: Family? = nil) throws {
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
        try family?.validate(overrides)
        self.family = family == Family() ? nil : family
        self.options = options.isEmpty ? nil : options
        self.id = id; self.name = name; self.overrides = overrides
    }

    private static let allowedKeys: Set<String> = ["id", "name", "overrides", "options", "family"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(id: o.get("id"), name: o.get("name"), overrides: o.get("overrides"), options: o.get("options", default: []), family: o.getPresent("family"))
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
            // Equal sizes can differ by rounding in their formulas or units.
            let tolerance = max(abs(x), abs(y)) * 1e-12
            valid = relation == .lessThan ? x < y - tolerance : x <= y + tolerance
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
    public let family: ModelConfiguration.Family?
    public init(configurationID: CADID?, name: String, values: [Cell], options: [ModelConfiguration.Option]?, family: ModelConfiguration.Family? = nil) {
        self.family = family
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
                try next.editConfiguration(id, name: row.name, overriding: edits, options: row.options, family: row.family)
            } catch { throw SketchError.invalid("“\(row.name)” — \(error.localizedDescription)") }
        }
        try next.validateFamilies()
        // Resolve after staging the whole table so order never affects a child.
        for variant in next.configurations {
            let chain = try next.familyChain(variant.id)
            guard chain.contains(where: { changed.contains($0.id) }) else { continue }
            do {
                var check = next
                try check.applyConfiguration(variant.id)
                _ = try check.parameterValues()
            } catch { throw SketchError.invalid("“\(variant.name)” — \(error.localizedDescription)") }
        }
        self = next
    }
}

extension PartManifest {
    func familyChain(_ id: CADID) throws -> [ModelConfiguration] {
        var seen = Set<CADID>(), chain = [ModelConfiguration]()
        var next: CADID? = id
        while let key = next {
            guard seen.insert(key).inserted, let item = configurations.first(where: { $0.id == key }) else {
                throw SketchError.invalid("Choose an existing parent without a configuration cycle.")
            }
            chain.append(item)
            next = item.family?.parentID
        }
        return chain.reversed()
    }

    public func resolvedConfiguration(_ id: CADID) throws -> ModelConfiguration {
        let chain = try familyChain(id)
        guard var result = chain.first else { throw SketchError.invalid("Choose a configuration.") }
        for row in chain.dropFirst() {
            let inherited = Set(row.family?.inherited ?? [])
            let cells = try row.overrides.map { cell in
                guard inherited.contains(cell.id) else { return cell }
                guard let source = result.overrides.first(where: { $0.id == cell.id }) else {
                    throw SketchError.invalid("Recapture the parent to inherit “\(cell.parameterName)”.")
                }
                return source
            }
            var family = row.family
            if let properties = result.properties {
                family?.properties = properties.merging(row.properties ?? [:]) { _,child in child }
            }
            let options = result.choices.filter { old in
                !row.choices.contains(where: { $0.kind == old.kind && $0.target == old.target })
            } + row.choices
            result = try ModelConfiguration(id:row.id,name:row.name,overrides:cells,options:options,family:family)
        }
        return result
    }

    func validateFamilies() throws {
        var numbers = Set<String>()
        for row in configurations {
            if let number = row.partNumber, !numbers.insert(ModelConfiguration.nameKey(number)).inserted {
                throw SketchError.invalid("Part number “\(number)” is already in use.")
            }
            if row.family?.parentID != nil { _ = try resolvedConfiguration(row.id) }
        }
    }

    mutating func configureChoice(_ option: ModelConfiguration.Option, switches: inout Set<CADID>) throws {
        let id = option.target
        func toggle(_ selector: CADID, branch: Bool, enabled: Bool, in manifest: inout PartManifest) throws {
            let ids = branch ? manifest.componentHierarchy.branch(selector) : []
            let indices = manifest.features.indices.filter {
                branch ? ids.contains(manifest.features[$0].componentID) : manifest.features[$0].id == selector
            }
            guard !indices.isEmpty else { throw SketchError.invalid("Missing or empty configuration target \(selector).") }
            for i in indices {
                guard switches.insert(manifest.features[i].id).inserted else {
                    throw SketchError.invalid("Configure a feature or its component, not both.")
                }
                manifest.features[i].enabled = enabled
            }
        }
        switch option.kind {
        case .feature, .component:
            var enabled = option.value == "on"
            if option.value.hasPrefix("if:") {
                let key = option.value.dropFirst(3).lowercased()
                guard let parameter = parameters?.first(where: { parameterIdentity(named:$0.name)?.description == key }),
                      parameter.kind == .number, let n = try parameterValues()[parameter.name]?.value, n == 0 || n == 1 else {
                    throw SketchError.invalid("Conditional suppression needs an existing Number equal to 0 or 1.")
                }
                enabled = n == 1
            }
            try toggle(id,branch:option.kind == .component,enabled:enabled,in:&self)
        case .substitute:
            guard let other = components.dropFirst().first(where: { $0.id.description == option.value.lowercased() }) else {
                throw SketchError.invalid("Choose an alternative component.")
            }
            try toggle(id,branch:true,enabled:false,in:&self)
            try toggle(other.id,branch:true,enabled:true,in:&self)
        case .jointPosition:
            var joints = assemblyJoints
            guard let i = joints.firstIndex(where: { $0.id == id }), let n = Double(option.value) else {
                throw SketchError.invalid("Choose an existing joint and its primary position.")
            }
            joints[i] = try joints[i].withPosition(joints[i].kind.isAngular ? n * .pi / 180 : n)
            try setAssemblyConfiguration(.init(joints:joints,drives:screwDrives))
        case .patternCount:
            let fields: Set<ModelInputError.Field> = [.instances,.columns,.rows]
            guard let i = features.firstIndex(where: { $0.id == id }),
                  let field = features[i].parameters.expressionFields.first(where: { fields.contains($0.0) })?.0, !features[i].expressions.contains(where: { $0.field == field }) else {
                throw SketchError.invalid("Choose a pattern with a free count. For a bound count configure its driving parameter.")
            }
            let value = try ParameterFormula(option.value,unit:.mm)
            features[i].parameters = try features[i].parameters.resolving([.init(field:field,formula:value)],parameters:[:])
        case .finish, .density:
            guard let i = bodies.firstIndex(where: { $0.id == id }) else {
                throw SketchError.invalid("The configured body \(id) is missing.")
            }
            if option.kind == .density { bodies[i].densityKgM3 = Double(option.value) }
            else if let preset = BodyAppearancePreset.allCases.first(where: { $0.rawValue == option.value }) {
                bodies[i].appearance = preset
            }
        }
    }
}
