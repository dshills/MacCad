import Combine
import CoreFoundation
import Foundation

struct ModelingWorkflow: Identifiable {
    typealias Object = MCPServer.Object
    static let maximumInputs = 32
    static let formatVersion = 1

    enum InputType: String, CaseIterable {
        case string, number, boolean

        init?(_ value: Any) {
            if value is String { self = .string }
            else if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { self = .boolean }
            else if let number = value as? NSNumber, number.doubleValue.isFinite { self = .number }
            else { return nil }
        }

        var title: String {
            switch self {
            case .string: "Text"
            case .number: "Number"
            case .boolean: "On/Off"
            }
        }
    }

    struct Variable: Identifiable {
        var id: String { name }
        let name: String
        let type: InputType
        let defaultValue: Any

        var object: Object { ["name": name, "type": type.rawValue, "defaultValue": defaultValue] }
    }

    struct Argument: Identifiable, Hashable {
        let step: Int
        let path: [String]
        let type: InputType
        var id: Self { self }
        var title: String { path.joined(separator: " › ") }
    }

    var id: UUID
    var name: String
    private(set) var variables: [Variable]
    private(set) var steps: [Object]

    var object: Object {
        ["version": Self.formatVersion, "id": id.uuidString.lowercased(), "name": name,
         "variables": variables.map(\.object), "steps": steps]
    }

    init(name: String, steps: [Object]) throws {
        try self.init(object: ["version": Self.formatVersion, "id": UUID().uuidString, "name": name,
                               "variables": [], "steps": steps])
    }

    init(object: Object) throws {
        guard Set(object.keys) == ["version", "id", "name", "variables", "steps"],
              Self.index(object["version"]) == Self.formatVersion,
              let idText = object["id"] as? String, let id = UUID(uuidString: idText),
              let name = object["name"] as? String,
              let storedVariables = object["variables"] as? [Object], storedVariables.count <= Self.maximumInputs,
              let steps = object["steps"] as? [Object] else {
            throw MCPFailure("This is not a supported MacCad workflow file.")
        }
        self.id = id
        self.name = try Self.validName(name)
        self.steps = steps
        var names: Set<String> = []
        variables = try storedVariables.map { item in
            guard Set(item.keys) == ["name", "type", "defaultValue"],
                  let name = item["name"] as? String, Self.isIdentifier(name), names.insert(name).inserted,
                  let typeText = item["type"] as? String, let type = InputType(rawValue: typeText),
                  let value = item["defaultValue"], InputType(value) == type else {
                throw MCPFailure("A workflow input needs a unique identifier and a matching text, number, or on/off default.")
            }
            return Variable(name: name, type: type, defaultValue: value)
        }
        _ = try plan(values: [:])
        _ = try encoded()
    }

    static func validName(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(name.utf8.count), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw MCPFailure("Enter a workflow name of 1 to 128 UTF-8 bytes.")
        }
        return name
    }

    private static func isIdentifier(_ name: String) -> Bool {
        name.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]{0,47}/#) != nil
    }

    func plan(values: Object) throws -> MacCadModelingPlan {
        var inputs = Dictionary(uniqueKeysWithValues: variables.map { ($0.name, $0.defaultValue) })
        let types = Dictionary(uniqueKeysWithValues: variables.map { ($0.name, $0.type) })
        for (key, value) in values {
            guard let type = types[key], InputType(value) == type else {
                throw MCPFailure("Check the name and value type for workflow input \(key).")
            }
            inputs[key] = value
        }
        guard try JSONSerialization.data(withJSONObject: inputs).count <= MacCadModelingPlan.maximumBytes else {
            throw MCPFailure("Workflow inputs exceed 256 KiB.")
        }
        var remaining = MacCadModelingPlan.maximumBytes
        var earlierAliases: Set<String> = []
        let objects = try steps.enumerated().map { index, step in
            let mapped = try step.mapValues {
                try Self.resolveInput($0, inputs: inputs, aliases: earlierAliases, step: index, depth: 0, remaining: &remaining)
            }
            if let alias = step["as"] as? String { earlierAliases.insert(alias) }
            return mapped
        }
        return try MacCadModelingPlan(label: name, objects: objects)
    }

    func encoded() throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        guard data.count <= MacCadModelingPlan.maximumBytes else { throw MCPFailure("The workflow exceeds 256 KiB.") }
        return data
    }

    static func read(_ url: URL) throws -> ModelingWorkflow {
        try ModelingWorkflow(object: decodeObject(readBounded(url)))
    }

    static func decodeObject(_ data: Data) throws -> Object {
        guard let object = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw MCPFailure("Choose a MacCad workflow JSON object.")
        }
        return object
    }

    static func readBounded(_ url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw MCPFailure("Choose a regular workflow JSON file.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: MacCadModelingPlan.maximumBytes + 1) ?? Data()
        guard data.count <= MacCadModelingPlan.maximumBytes else { throw MCPFailure("The workflow file exceeds 256 KiB.") }
        return data
    }

    func stepTitle(_ index: Int) -> String {
        let step = steps[index], args = step["arguments"] as? Object
        if let feature = args?["feature"] as? Object, let name = feature["name"] as? String { return name }
        return (step["command"] as? String).flatMap(MacCadModelingPlan.Command.init)?.title ?? "Modeling step"
    }

    func arguments(in step: Int) -> [Argument] {
        guard steps.indices.contains(step), let args = steps[step]["arguments"] as? Object else { return [] }
        func leaves(_ value: Any, path: [String]) -> [Argument] {
            guard path.count <= 16 else { return [] }
            if let primitive = Self.adjustableValue(value), let type = InputType(primitive) {
                return [Argument(step: step, path: path, type: type)]
            }
            if let object = value as? Object {
                if object.keys.contains(where: { $0.hasPrefix("$") }) { return [] }
                return object.sorted { $0.key < $1.key }.flatMap { leaves($0.value, path: path + [$0.key]) }
            }
            if let array = value as? [Any] {
                return array.enumerated().flatMap { leaves($1, path: path + [String($0)]) }
            }
            return []
        }
        return leaves(args, path: [])
    }

    mutating func parameterize(step: Int, path: [String], name input: String) throws {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard variables.count < Self.maximumInputs, Self.isIdentifier(name), !variables.contains(where: { $0.name == name }) else {
            throw MCPFailure("Enter a unique input name using letters, digits, and underscores. A workflow can have 32 inputs.")
        }
        guard steps.indices.contains(step), (1...16).contains(path.count), let args = steps[step]["arguments"] as? Object else {
            throw MCPFailure("Choose a step and an editable argument.")
        }
        func replace(_ value: Any, at remainingPath: ArraySlice<String>) throws -> (Any, Variable) {
            guard let key = remainingPath.first else {
                guard let primitive = Self.adjustableValue(value), let type = InputType(primitive) else {
                    throw MCPFailure("Choose a text, number, or on/off value.")
                }
                return (["$variable": name], Variable(name: name, type: type, defaultValue: primitive))
            }
            if var object = value as? Object, !object.keys.contains(where: { $0.hasPrefix("$") }), let child = object[key] {
                let (new, variable) = try replace(child, at: remainingPath.dropFirst())
                object[key] = new
                return (object, variable)
            }
            if var list = value as? [Any], let index = Int(key), list.indices.contains(index) {
                let (new, variable) = try replace(list[index], at: remainingPath.dropFirst())
                list[index] = new
                return (list, variable)
            }
            throw MCPFailure("That workflow argument is unavailable.")
        }
        let (updated, variable) = try replace(args, at: path[...])
        var edited = self
        edited.steps[step]["arguments"] = updated
        edited.variables.append(variable)
        _ = try edited.plan(values: [:])
        _ = try edited.encoded()
        self = edited
    }

    private static func adjustableValue(_ value: Any) -> Any? {
        if let object = value as? Object, object.count == 1, let literal = object["$literal"] as? String { return literal }
        guard InputType(value) != nil, (value as? String)?.hasPrefix("$") != true else { return nil }
        return value
    }

    private static func resolveInput(_ value: Any, inputs: Object, aliases: Set<String>, step: Int,
                                     depth: Int, remaining: inout Int) throws -> Any {
        guard depth <= 32 else { throw MCPFailure("Workflow arguments exceed the nesting limit.") }
        if let object = value as? Object {
            if let key = object["$variable"] as? String, object.count == 1, let value = inputs[key] {
                remaining -= try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed).count
                guard remaining >= 0 else { throw MCPFailure("Resolved workflow inputs exceed 256 KiB.") }
                if let string = value as? String, string.hasPrefix("$") { return ["$literal": string] }
                return value
            }
            if let reference = object["$result"] as? Object, object.count == 1,
               Set(reference.keys) == ["step", "path"], let target = index(reference["step"]), target < step,
               let path = reference["path"] as? [Any], path.count <= 16 {
                let resolved = try path.map {
                    try resolveInput($0, inputs: inputs, aliases: aliases, step: step, depth: depth + 1, remaining: &remaining)
                }
                return ["$result": ["step": target, "path": resolved]]
            }
            if object.count == 1, object["$literal"] is String { return object }
            if let parts = object["$join"] as? [Any], object.count == 1, (1...32).contains(parts.count) {
                return ["$join": try parts.map {
                    try resolveInput($0, inputs: inputs, aliases: aliases, step: step, depth: depth + 1, remaining: &remaining)
                }]
            }
            guard !object.keys.contains(where: { $0.hasPrefix("$") }) else {
                throw MCPFailure("Workflow step \(step + 1) has an unknown input or invalid result reference.")
            }
            return try object.mapValues { try resolveInput($0, inputs: inputs, aliases: aliases, step: step, depth: depth + 1, remaining: &remaining) }
        }
        if let array = value as? [Any] {
            return try array.map { try resolveInput($0, inputs: inputs, aliases: aliases, step: step, depth: depth + 1, remaining: &remaining) }
        }
        if let text = value as? String, text.hasPrefix("$"),
           !aliases.contains(String(text.dropFirst().prefix { $0 != "." })) {
            throw MCPFailure("Workflow step \(step + 1) has an unknown or forward result alias.")
        }
        return value
    }

    private static func index(_ value: Any?) -> Int? {
        guard let value, InputType(value) == .number, let number = value as? NSNumber,
              let integer = Int(exactly: number.doubleValue), integer >= 0 else { return nil }
        return integer
    }
}

@MainActor
final class ModelingWorkflowLibrary: ObservableObject {
    private static let maxWorkflows = 30
    private let file: URL
    private var damaged = false
    private var storedData: Data?
    @Published private(set) var workflows: [ModelingWorkflow] = []
    @Published private(set) var storageIssue: String?

    init(file: URL) {
        self.file = file
        do {
            let data = try ModelingWorkflow.readBounded(file)
            let object = try ModelingWorkflow.decodeObject(data)
            guard Set(object.keys) == ["version", "workflows"], let version = object["version"] as? NSNumber,
                  ModelingWorkflow.InputType(version) == .number, version.doubleValue == 1,
                  let items = object["workflows"] as? [ModelingWorkflow.Object], items.count <= Self.maxWorkflows else {
                throw MCPFailure("Invalid workflow library format.")
            }
            let decoded = try items.map(ModelingWorkflow.init(object:))
            guard Set(decoded.map(\.id)).count == decoded.count else { throw MCPFailure("Duplicate workflow IDs.") }
            workflows = decoded
            storedData = data
        } catch {
            if !FileManager.default.fileExists(atPath: file.path) { return }
            damaged = true
            storageIssue = "The saved workflow library could not be read. MacCad kept that file intact. Export any workflows you save in this session."
        }
    }

    func workflow(_ id: UUID) throws -> ModelingWorkflow {
        guard let workflow = workflows.first(where: { $0.id == id }) else { throw MCPFailure("The workflow is unavailable.") }
        return workflow
    }

    func save(_ workflow: ModelingWorkflow, overwrite: Bool = false) throws {
        var proposed = workflows
        if let index = proposed.firstIndex(where: { $0.id == workflow.id }) {
            guard overwrite else { throw MCPFailure("This workflow already exists. Choose Replace to update it.") }
            proposed[index] = workflow
        } else {
            guard proposed.count < Self.maxWorkflows else { throw MCPFailure("The library can contain 30 workflows.") }
            proposed.append(workflow)
        }
        try update(proposed)
    }

    func remove(_ id: UUID) throws {
        _ = try workflow(id)
        try update(workflows.filter { $0.id != id })
    }

    @discardableResult
    func importWorkflow(from url: URL) throws -> ModelingWorkflow {
        var imported = try ModelingWorkflow.read(url)
        imported.id = UUID()
        try save(imported)
        return imported
    }

    private func update(_ entries: [ModelingWorkflow]) throws {
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "workflows": entries.map(\.object)], options: .sortedKeys)
        guard data.count <= MacCadModelingPlan.maximumBytes else { throw MCPFailure("The workflow library exceeds 256 KiB.") }
        if !damaged {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try persist(data)
                storageIssue = nil
            } catch {
                storageIssue = "\(error.localizedDescription) Export the changed workflows before quitting."
            }
        }
        workflows = entries
    }

    private func persist(_ data: Data) throws {
        let expected = storedData
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { location in
            do {
                let current = FileManager.default.fileExists(atPath: location.path) ? try ModelingWorkflow.readBounded(location) : nil
                guard current == expected else { throw MCPFailure("Another MacCad window or process changed the saved library.") }
                try data.write(to: location, options: .atomic)
            } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
        storedData = data
    }
}
