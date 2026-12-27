import Foundation
import MacCadCore

struct ScriptControl: Codable, Identifiable, Sendable {
    let name, label: String
    let value, min, max, step: Double
    let choices: [String]?
    var id: String { name }
}

enum ScriptRuntime {
    struct Input: Encodable, Equatable, Sendable {
        let source: String
        let values: [String: Double]
        let stopLine: Int?
        let namespace: UUID
    }
    struct Diagnostic: Decodable, LocalizedError {
        let error: String
        let line: Int?
        var errorDescription: String? { error }
    }
    struct Output: Decodable, Sendable {
        let pythonVersion: String
        let manifest: PartManifest
        let controls: [ScriptControl]
        let log: [String]
        let lines: [String: Int]
        let stoppedLine: Int?
        let title: String
    }
    static func resource(_ name: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: "py", subdirectory: "ScriptStudio") else {
            throw MCPFailure("The bundled \(name).py is missing.")
        }
        return url
    }

    // Resolve only known local installations. The /usr/bin/python3 launcher
    // can bring up a developer tools installation dialog on a clean Mac.
    static var installations: [String] {
        let paths = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3",
                     "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
                     "/Library/Developer/CommandLineTools/usr/bin/python3",
                     "/Applications/Xcode.app/Contents/Developer/usr/bin/python3"]
        var found = Set<URL>()
        return paths.filter { path in
            FileManager.default.isExecutableFile(atPath: path) &&
                found.insert(URL(fileURLWithPath: path).resolvingSymlinksInPath()).inserted
        }
    }
    static let missing = "Install Python 3.9 or newer from python.org or Homebrew and reopen Script Studio. Saved geometry still works."

    /// SCR-01. Only the bundled interpreter is executable. User text travels as JSON data.
    static func evaluate(_ input: Input, python: String) async throws -> Data {
        guard input.source.utf8.count <= 131072, input.values.count <= 128 else {
            throw MCPFailure("Use at most 128 KiB of source and 128 controls.")
        }
        let fm = FileManager.default
        guard installations.contains(python) else { throw MCPFailure(missing) }
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let request = directory.appendingPathComponent("request.json")
        let response = directory.appendingPathComponent("response.json")
        try JSONEncoder().encode(input).write(to: request)
        try Data().write(to: response)
        let reader = try FileHandle(forReadingFrom: request)
        let writer = try FileHandle(forWritingTo: response)
        defer { try? reader.close(); try? writer.close() }
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: python)
        worker.currentDirectoryURL = directory
        worker.arguments = ["-I", "-S", "-B", try resource("maccad").path]
        worker.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
        worker.standardInput = reader
        worker.standardOutput = writer
        worker.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try worker.run()
        defer { if worker.isRunning { worker.terminate() } }
        let deadline = ContinuousClock.now + .seconds(10)
        while worker.isRunning {
            guard ContinuousClock.now < deadline else { throw MCPFailure("The script exceeded ten seconds.") }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard try writer.offset() <= PartManifest.maximumManifestBytes else { throw MCPFailure("The generated history exceeds 32 MiB.") }
        let data = try Data(contentsOf: response)
        if let issue = try? JSONDecoder().decode(Diagnostic.self, from: data) { throw issue }
        guard !data.isEmpty, worker.terminationStatus == 0 else {
            throw MCPFailure("Could not run the Script Studio worker. Check your Python 3 installation and script limits.")
        }
        return data
    }
}

enum ScriptRecording {
    typealias Object = MCPServer.Object

    static func python(_ steps: [Object]) throws -> String {
        guard !steps.isEmpty else { throw MCPFailure("No supported modeling commands were recorded.") }
        var parameters: [String] = [], commands: [String] = []
        func literal(_ value: Any) throws -> String {
            if let object = value as? Object {
                let pairs = try object.keys.sorted().map { try literal($0) + ": " + literal(object[$0]!) }
                return "{" + pairs.joined(separator: ", ") + "}"
            }
            if let array = value as? [Any] { return "[" + (try array.map(literal)).joined(separator: ", ") + "]" }
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "True" : "False" }
            if value is NSNull { return "None" }
            return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
        }
        for (index, step) in steps.enumerated() {
            guard let command = step["command"] as? String, let args = step["arguments"] as? Object else {
                throw MCPFailure("The recorded step has no command or arguments.")
            }
            func fields(_ object: Object) throws -> String {
                let pairs = try object.keys.sorted().map { key -> String in
                    var text = try literal(object[key]!)
                    if ["feature","parameters"].contains(key), let nested = object[key] as? Object {
                        text = try fields(nested)
                    } else if ["width","height","depth","diameter","radius","distance"].contains(key),
                              let number = object[key] as? NSNumber, number.doubleValue > 0, parameters.count < 32 {
                        let name = "\(key)_\(index + 1)"
                        parameters.append("\(name) = parameter('\(name)', \(text), \(number.doubleValue / 4), \(number.doubleValue * 3), \(min(number.doubleValue / 4, 1)))")
                        text = name
                    }
                    return try literal(key) + ": " + text
                }
                return "{" + pairs.joined(separator: ", ") + "}"
            }
            commands.append("command('\(command)', \(try fields(args)))")
        }
        let source = (["from maccad import *", "title('Recorded workflow')"] + parameters + [""] + commands).joined(separator: "\n")
        guard source.utf8.count <= 131072 else { throw MCPFailure("Use a shorter recording for Script Studio.") }
        return source
    }
}
