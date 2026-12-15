import Foundation
import MacCadSketch

/// Inert, versioned data. The app checks the current requirements schema
/// before interpreting any field. Opening a part never executes a check.
public struct SavedDesignChecks: Codable, Equatable, Sendable {
    private let version: Int
    private let checks: [[String: Value]]
    let bindings: [String: CADID]
    public var count: Int { checks.count }

    public init(json: Data, in manifest: PartManifest) throws {
        guard json.count <= 65_536 else { throw SketchError.invalid("Keep the design checks within 64 KiB.") }
        version = 1
        checks = try JSONDecoder().decode([[String: Value]].self, from: json)
        var ids = [String: CADID]()
        for name in try Self.inputs(checks) {
            guard let id = manifest.parameterIdentity(named: name) else {
                throw SketchError.invalid("Save a named parameter for “\(name)” before storing its tolerance.")
            }
            ids[name] = id
        }
        bindings = ids
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: CodingKeys.self)
        version = try object.decode(Int.self, forKey: .version)
        checks = try object.decode([[String: Value]].self, forKey: .checks)
        bindings = try object.decode([String: CADID].self, forKey: .bindings)
        let inputs = try Self.inputs(checks)
        guard version == 1, Set(bindings.keys) == inputs, Set(bindings.values).count == inputs.count,
              try JSONEncoder().encode(checks).count <= 65_536 else {
            throw SketchError.invalid("Invalid stored design checks or parameter bindings.")
        }
    }

    /// Resolve by identity on each use. Deleting and reusing a name must
    /// never redirect a tolerance to a different parameter.
    public func resolvedJSON(in manifest: PartManifest) throws -> Data {
        var resolved = checks
        for i in checks.indices {
            guard case .array(var bands) = checks[i]["deviations"] else { continue }
            for j in bands.indices {
                guard case .object(var values) = bands[j], case .text(let name) = values["name"],
                      let id = bindings[name], let current = manifest.parameterName(for: id) else {
                    throw SketchError.invalid("A saved tolerance lost its parameter. Replace or clear the saved design checks.")
                }
                values["name"] = .text(current)
                bands[j] = .object(values)
            }
            resolved[i]["deviations"] = .array(bands)
        }
        return try JSONEncoder().encode(resolved)
    }

    private static func inputs(_ list: [[String: Value]]) throws -> Set<String> {
        guard (1...16).contains(list.count) else { throw SketchError.invalid("Store 1–16 named design checks.") }
        var names = Set<String>()
        for entry in list {
            guard case .text(let title) = entry["name"], (1...100).contains(title.count) else {
                throw SketchError.invalid("Each saved design check needs a name.")
            }
            guard let deviations = entry["deviations"] else { continue }
            guard case .array(let bands) = deviations, (1...5).contains(bands.count) else {
                throw SketchError.invalid("Invalid saved design tolerances.")
            }
            for band in bands {
                guard case .object(let fields) = band, case .text(let name) = fields["name"] else {
                    throw SketchError.invalid("Missing saved tolerance parameter.")
                }
                names.insert(name)
            }
        }
        return names
    }

    // Keep the native package readable and preserve booleans separately
    // from 0 and 1. Numeric requirements use double precision throughout.
    private enum Value: Codable, Equatable, Sendable {
        case text(String), number(Double), flag(Bool), object([String: Value]), array([Value])

        init(from decoder: Decoder) throws {
            guard decoder.codingPath.count < 16 else { throw SketchError.invalid("Design check nesting too deep.") }
            let box = try decoder.singleValueContainer()
            if let text = try? box.decode(String.self) { self = .text(text) }
            else if let flag = try? box.decode(Bool.self) { self = .flag(flag) }
            else if let number = try? box.decode(Double.self), number.isFinite { self = .number(number) }
            else if let list = try? box.decode([Value].self) { self = .array(list) }
            else { self = .object(try box.decode([String: Value].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var box = encoder.singleValueContainer()
            switch self {
            case .text(let value): try box.encode(value)
            case .number(let value): try box.encode(value)
            case .flag(let value): try box.encode(value)
            case .object(let value): try box.encode(value)
            case .array(let value): try box.encode(value)
            }
        }
    }
}
