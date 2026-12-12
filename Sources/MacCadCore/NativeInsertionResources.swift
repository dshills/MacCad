import Foundation
import MacCadSketch

/// Names and immutable payloads that can be safely carried into an existing document.
struct NativeInsertionResources {
    let definitions: [DocumentParameter]
    let payloads: [PayloadRecord]
    let geometry: [String: Data]
    private let parameterNames: [String: String]
    private let payloadPaths: [String: String]

    init(source: PartPackage, destination: PartPackage, selectedFeatures: [Feature], usesSelectedParameters: Bool) throws {
        let sourceParameters = source.manifest.parameters ?? []
        let incoming = usesSelectedParameters ? try Self.requiredParameters(sourceParameters, for: selectedFeatures) : sourceParameters
        let existing = destination.manifest.parameters ?? []
        guard existing.count + incoming.count <= 128 else {
            throw SketchError.invalid("Inserting this model would exceed the document's 128 named parameter limit.")
        }
        let existingNames = Set(existing.map(\.name))
        var occupied = existingNames.union(incoming.map(\.name)), parameterNames: [String: String] = [:]
        for parameter in incoming where existingNames.contains(parameter.name) {
            for index in 2...129 {
                let suffix = "_\(index)"
                let candidate = String(parameter.name.prefix(64 - suffix.count)) + suffix
                if occupied.insert(candidate).inserted {
                    parameterNames[parameter.name] = candidate
                    break
                }
            }
            guard parameterNames[parameter.name] != nil else {
                throw SketchError.invalid("Could not give ‘\(parameter.name)’ an independent parameter name.")
            }
        }
        self.parameterNames = parameterNames
        definitions = try existing + incoming.map { parameter in
            try DocumentParameter(name: parameterNames[parameter.name] ?? parameter.name, kind: parameter.kind,
                                  formula: Self.rewrite(parameter.formula, using: parameterNames))
        }

        let needed = Set(selectedFeatures.flatMap { feature -> [String] in
            if case .importSTEP(_, let parts) = feature.parameters { return parts.map(\.payloadPath) }
            return []
        })
        let sourceRecords = Dictionary(uniqueKeysWithValues: source.manifest.payloads.map { ($0.path, $0) })
        var payloads = destination.manifest.payloads, geometry = destination.geometry
        var reserved = Set(payloads.map(\.path)).union(needed).union(geometry.keys)
        var identical = Dictionary(grouping: payloads.filter { $0.purpose == .importedBRep }, by: \.sha256)
        var budget = try ImportedGeometryBudget(payloads: payloads), payloadPaths: [String: String] = [:]
        for path in needed.sorted() {
            try Task.checkCancellation()
            guard let record = sourceRecords[path], record.purpose == .importedBRep, let bytes = source.geometry[path],
                  record.lengthBytes == bytes.count, record.sha256 == bytes.sha256Hex else {
                throw SketchError.invalid("The reusable model has an invalid or missing STEP payload.")
            }
            if let shared = identical[record.sha256]?.first(where: { $0.lengthBytes == bytes.count && geometry[$0.path] == bytes }) {
                payloadPaths[path] = shared.path
                continue
            }
            try budget.include(bytes: bytes.count)
            let newPath: String
            if geometry[path] == nil, !payloads.contains(where: { $0.path == path }) {
                newPath = path
            } else {
                var fresh: String?
                for _ in 0..<16 {
                    let candidate = "geometry/\(CADID()).brep"
                    if reserved.insert(candidate).inserted { fresh = candidate; break }
                }
                guard let fresh else { throw SketchError.invalid("Could not assign an independent STEP payload path.") }
                newPath = fresh
            }
            let imported = PayloadRecord(path: newPath, bytes: bytes)
            payloads.append(imported)
            identical[imported.sha256, default: []].append(imported)
            geometry[newPath] = bytes
            payloadPaths[path] = newPath
        }
        self.payloads = payloads
        self.geometry = geometry
        self.payloadPaths = payloadPaths
    }

    func formula(_ formula: ParameterFormula) throws -> ParameterFormula {
        try Self.rewrite(formula, using: parameterNames)
    }

    func importedPart(_ part: ImportedPart, newBodyID: CADID) throws -> ImportedPart {
        guard let path = payloadPaths[part.payloadPath] else {
            throw SketchError.invalid("Could not assign the embedded geometry to its copied body.")
        }
        return part.assigningBodyID(newBodyID, payloadPath: path)
    }

    private static func requiredParameters(_ source: [DocumentParameter], for features: [Feature]) throws -> [DocumentParameter] {
        let definitions = Dictionary(uniqueKeysWithValues: source.map { ($0.name, $0) })
        var pending = try features.flatMap(\.expressions).flatMap { try $0.formula.references() }
        var names: Set<String> = []
        while let name = pending.popLast() {
            try Task.checkCancellation()
            guard names.insert(name).inserted else { continue }
            guard let definition = definitions[name] else {
                throw SketchError.invalid("The selected history requires the missing parameter ‘\(name)’.")
            }
            pending.append(contentsOf: try definition.formula.references())
        }
        return source.filter { names.contains($0.name) }
    }

    private static func rewrite(_ formula: ParameterFormula, using names: [String: String]) throws -> ParameterFormula {
        try formula.references().sorted().reduce(formula) { rewritten, original in
            guard let name = names[original] else { return rewritten }
            return try rewritten.renamingReference(original, to: name)
        }
    }
}
