import Foundation
import MacCadSketch

/// Names and immutable payloads that can be safely carried into an existing document.
struct NativeInsertionResources {
    let parameters: CopiedParameterBindings
    let payloads: [PayloadRecord]
    let geometry: [String: Data]
    private let payloadPaths: [String: String]

    init(source: PartPackage, destination: PartPackage, selectedFeatures: [Feature], usesSelectedParameters: Bool) throws {
        let sourceParameters = source.manifest.parameters ?? []
        let expressions = selectedFeatures.flatMap(\.expressions).map(\.formula)
        let incoming = usesSelectedParameters
            ? try CopiedParameterBindings.required(by: expressions, in: source.manifest, keepingMissingLinks: true) : sourceParameters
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
        parameters = try CopiedParameterBindings(source: source.manifest, destination: destination.manifest, incoming: incoming,
                                                 names: parameterNames, expressions: expressions)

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
        try parameters.formula(formula)
    }

    func importedPart(_ part: ImportedPart, newBodyID: CADID) throws -> ImportedPart {
        guard let path = payloadPaths[part.payloadPath] else {
            throw SketchError.invalid("Could not assign the embedded geometry to its copied body.")
        }
        return part.assigningBodyID(newBodyID, payloadPath: path)
    }
}

/// A copy preserves the source links within its own branch. Receiving definitions and locks stay untouched.
struct CopiedParameterBindings {
    let manifest: PartManifest
    private let remapping: Remapping

    init(source: PartManifest, destination: PartManifest, incoming: [DocumentParameter], names: [String: String],
         expressions: [ParameterFormula]) throws {
        var source = source
        source.setParameters(source.parameters ?? [])
        let oldIDs = source.parameterIDsByName, oldNames = source.parameterNamesByID
        let existing = destination.parameters ?? []
        let copies = incoming.map { definition in
            DocumentParameter(name: names[definition.name] ?? definition.name, kind: definition.kind, formula: definition.formula)
        }
        var staged = destination
        staged.setParameters(existing + copies)
        var copiedIDs: [CADID: CADID] = [:]
        for (original, copy) in zip(incoming, copies) {
            guard let old = oldIDs[original.name], let new = staged.parameterIdentity(named: copy.name), old != new else {
                throw SketchError.invalid("Could not allocate an independent identity for parameter ‘\(original.name)’.")
            }
            copiedIDs[old] = new
        }

        // Missing IDs also belong to the copied history. Even a receiving document that has an
        // older snapshot of the same definition must not silently supply those missing values.
        let retired = Set((expressions + incoming.map(\.formula)).flatMap { ($0.parameterBindings ?? [:]).values })
            .subtracting(oldNames.keys)
        var occupied = Set(oldIDs.values).union(staged.parameterIDsByName.values).union(retired)
        for missing in retired {
            var copied = CADID()
            while !occupied.insert(copied).inserted { copied = CADID() }
            copiedIDs[missing] = copied
        }
        let mapper = Remapping(sourceIDs: oldIDs, sourceNames: oldNames, destinationNames: names, destinationIDs: copiedIDs)
        let rewritten = try copies.map { definition in
            try DocumentParameter(name: definition.name, kind: definition.kind, formula: mapper.formula(definition.formula))
        }
        staged.setParameters(existing + rewritten)
        manifest = staged
        remapping = mapper
    }

    func formula(_ formula: ParameterFormula) throws -> ParameterFormula { try remapping.formula(formula) }

    static func required(by expressions: [ParameterFormula], in manifest: PartManifest,
                         keepingMissingLinks: Bool = false) throws -> [DocumentParameter] {
        let definitions = manifest.parameters ?? []
        let byName = Dictionary(uniqueKeysWithValues: definitions.map { ($0.name, $0) })
        let namesByID = manifest.parameterNamesByID
        var pending = expressions, seen: Set<String> = []
        while let formula = pending.popLast() {
            try Task.checkCancellation()
            for symbol in try formula.references() {
                if keepingMissingLinks, let id = formula.parameterBindings?[symbol], namesByID[id] == nil { continue }
                let name = try formula.resolvingParameterName(symbol, namesByID: namesByID)
                guard seen.insert(name).inserted else { continue }
                guard let definition = byName[name] else {
                    throw SketchError.invalid("The selected history requires the missing parameter ‘\(name)’.")
                }
                pending.append(definition.formula)
            }
        }
        return definitions.filter { seen.contains($0.name) }
    }

    private struct Remapping {
        let sourceIDs: [String: CADID], sourceNames: [CADID: String]
        let destinationNames: [String: String], destinationIDs: [CADID: CADID]

        func formula(_ formula: ParameterFormula) throws -> ParameterFormula {
            let bound = try formula.bindingParameters(to: sourceIDs)
            var replacements: [String: String] = [:], owners: [String: CADID] = [:]
            var ambiguous = false
            for symbol in try bound.references() {
                guard let id = bound.parameterBindings?[symbol], let receivingID = destinationIDs[id] else {
                    throw SketchError.invalid("The copied history requires the missing parameter ‘\(symbol)’.")
                }
                let liveName = sourceNames[id]
                let newName = liveName.flatMap { destinationNames[$0] } ?? liveName ?? symbol
                if let owner = owners.updateValue(receivingID, forKey: newName), owner != receivingID { ambiguous = true }
                if newName != symbol { replacements[symbol] = newName }
            }
            // Old labels can share the same current spelling with a retired reference. Keep the
            // existing token spellings when unambiguously updating all of them is impossible.
            return try bound.remappingReferences(ambiguous ? [:] : replacements, parameterIDs: destinationIDs)
        }
    }
}
