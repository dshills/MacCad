import CoreFoundation
import Darwin
import Foundation

struct MCPFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// A client-supplied display label, never an authorization or trust decision.
struct MCPClientIdentity: Equatable {
    let name: String

    init(clientInfo: [String: Any]?) {
        for key in ["title", "name"] {
            guard let raw = clientInfo?[key] as? String else { continue }
            // Keep untrusted text on one line and out of the title bar's layout decisions.
            var text = ""
            for scalar in raw.unicodeScalars.prefix(96) {
                if scalar.properties.isDefaultIgnorableCodePoint { continue }
                if scalar.properties.isWhitespace || CharacterSet.controlCharacters.contains(scalar) {
                    if !text.isEmpty && !text.hasSuffix(" ") { text.append(" ") }
                } else {
                    text.unicodeScalars.append(scalar)
                }
            }
            if text.last == " " { text.removeLast() }
            if !text.isEmpty { name = text; return }
        }
        name = "Unknown client"
    }
}

@MainActor
final class MCPServer {
    typealias Object = [String: Any]

    /// A typed top-level member such as a complete model. Keep its bytes intact
    /// instead of decoding to Foundation containers just to serialize them again.
    struct EncodedMember {
        fileprivate let bytes: Data
        init(bytes: Data) { self.bytes = bytes }
        init<T: Encodable>(_ value: T) throws { bytes = try MCPServer.encoder.encode(value) }
    }

    nonisolated private static let encoder = JSONEncoder()

    struct ToolResult {
        let value: Object
        let pngs: [Data]

        func serialized() throws -> Data {
            let encoded = value.compactMapValues { $0 as? EncodedMember }
            guard !encoded.isEmpty else { return try JSONSerialization.data(withJSONObject: value) }
            let fields = value.filter { encoded[$0.key] == nil }
            var data = try JSONSerialization.data(withJSONObject: fields)
            data.reserveCapacity(data.count + encoded.values.reduce(0) { $0 + $1.bytes.count + 24 })
            data.removeLast() // Reopen the object to append the typed members.
            for (key, member) in encoded {
                if data.count > 1 { data.append(0x2C) }
                data.append(try MCPServer.encoder.encode(key))
                data.append(0x3A)
                data.append(member.bytes)
            }
            data.append(0x7D)
            return data
        }
    }

    struct Tool {
        let name: String
        let description: String
        let properties: Object
        let required: [String]
        let readOnly: Bool

        init(_ name: String, _ description: String, _ properties: Object = [:], requiring required: [String] = [],
             readOnly: Bool = false) {
            self.name = name
            self.description = description
            self.properties = properties
            self.required = required
            self.readOnly = readOnly
        }

        var schema: Object {
            let input: Object = ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
            return ["name": name, "description": description, "inputSchema": input,
                    "annotations": ["readOnlyHint": readOnly, "openWorldHint": false]]
        }

        func accepts(_ arguments: Object, excluding excluded: Set<String> = []) -> Bool {
            required.allSatisfy { excluded.contains($0) || arguments[$0] != nil } && arguments.allSatisfy { key, value in
                guard !excluded.contains(key), let schema = properties[key] as? Object else { return false }
                return Self.matches(value, schema: schema)
            }
        }

        private static func matches(_ value: Any, schema: Object) -> Bool {
            if let alternatives = schema["anyOf"] as? [Object] {
                guard alternatives.contains(where: { matches(value, schema: $0) }) else { return false }
                if schema.count == 1 { return true }
            }
            if let cases = schema["enum"] as? [String] {
                guard let string = value as? String else { return false }
                return cases.contains(string)
            }
            let singleType = schema["type"] as? String
            let multiTypes = singleType == nil ? (schema["type"] as? [String] ?? []) : []
            func allows(_ name: String) -> Bool { singleType == name || multiTypes.contains(name) }
            if value is NSNull { return allows("null") }
            if allows("string"), value is String { return true }
            if allows("object"), let object = value as? Object {
                guard let properties = schema["properties"] as? Object else { return true }
                guard (schema["required"] as? [String] ?? []).allSatisfy({ object[$0] != nil }) else { return false }
                return object.allSatisfy { key, item in
                    guard let itemSchema = properties[key] as? Object else { return false }
                    return matches(item, schema: itemSchema)
                }
            }
            if allows("array"), let list = value as? [Any], let item = schema["items"] as? Object {
                guard list.count >= (schema["minItems"] as? Int ?? 0),
                      list.count <= (schema["maxItems"] as? Int ?? Int.max) else { return false }
                return list.allSatisfy { matches($0, schema: item) }
            }
            guard let number = value as? NSNumber else { return false }
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return allows("boolean") }
            let numeric = number.doubleValue
            // Schemas are native Swift dictionaries. Both Int and Double are
            // valid bounds, and numeric enums must not accept boolean 0/1.
            guard numeric.isFinite else { return false }
            if let cases = schema["enum"] as? [NSNumber], !cases.contains(number) { return false }
            if let min = schema["minimum"] as? NSNumber, numeric < min.doubleValue { return false }
            if let max = schema["maximum"] as? NSNumber, numeric > max.doubleValue { return false }
            if let min = schema["exclusiveMinimum"] as? NSNumber, numeric <= min.doubleValue { return false }
            if let max = schema["exclusiveMaximum"] as? NSNumber, numeric >= max.doubleValue { return false }
            return allows("number") || (allows("integer") && numeric == numeric.rounded())
        }
    }

    private enum Phase { case new, initializing, ready }
    private var phase = Phase.new
    private var structuredOutput = true
    private var acceptsBatches = false
    private let toolsByName: [String: Tool]
    private let schemas: [Object]
    private var instructions: String {
        if toolsByName["maccad_new_document"] != nil {
            return Application.mcpMode.guidance + " Open or create a document, then use its document handle. Read model revisions and topology before editing. Document changes use MacCad's native undo history."
        }
        var text = Application.mcpMode.guidance + " This session lists a focused --mcp-tools catalog. Open or list documents with compact:true. Use design_brief to find body IDs and read the current revision."
        if toolsByName["maccad_probe_drivers"] != nil {
            text += " Probe drivers before choosing inputs. Poll study_status, preview a feasible row and review_changes before applying."
        }
        return text
    }
    private let invoke: @MainActor (String, Object) async throws -> ToolResult
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    nonisolated private static let messageLimit = 8 * 1024 * 1024

    init(tools: [Tool], invoke: @escaping @MainActor (String, Object) async throws -> ToolResult) {
        toolsByName = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })
        schemas = tools.map(\.schema)
        self.invoke = invoke
    }

    static func isolateOutput() throws -> FileHandle {
        let descriptor = dup(STDOUT_FILENO)
        guard descriptor >= 0 else { throw MCPFailure("Could not duplicate MCP stdout.") }
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else {
            close(descriptor)
            throw MCPFailure("Could not isolate MCP messages from native diagnostics.")
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    // Both unsolicited updates and RPC replies are complete newline-delimited
    // messages. Never block the editor on a client that has stopped reading.
    private actor Writer {
        let output: FileHandle
        init(_ output: FileHandle) { self.output = output }
        func write(_ message: Data) throws {
            var line = message
            line.append(10)
            try output.write(contentsOf: line)
        }
    }

    private var writer: Writer?
    private static let requestsURI = "maccad://collaborate/requests"
    private var subscribed = false
    var requestSnapshot: (() -> [Object])?
    var onInitialize: ((MCPClientIdentity) -> Void)?
    private var notifying = false
    private var changed = false
    // One cancellation handle per tool, even when several share a response frame.
    @MainActor private final class Call {
        let id: AnyHashable
        var cancelled = false
        var running: Task<Data?, Never>?
        init(_ id: AnyHashable) { self.id = id }
        func cancel() { cancelled = true; running?.cancel() }
    }
    private var calls: [AnyHashable: Call] = [:]
    private var disconnected = false

    func requestsChanged() {
        guard subscribed, let writer else { return }
        changed = true
        guard !notifying else { return }
        notifying = true
        Task {
            defer { notifying = false }
            while changed && subscribed {
                changed = false
                do {
                    let message: Object = ["jsonrpc": "2.0", "method": "notifications/resources/updated",
                                           "params": ["uri": Self.requestsURI]]
                    try await writer.write(JSONSerialization.data(withJSONObject: message))
                } catch { subscribed = false }
            }
        }
    }

    func start(output: FileHandle, onEOF: @escaping @MainActor @Sendable () -> Void) {
        signal(SIGPIPE, SIG_IGN)
        let sink = Writer(output)
        writer = sink
        let (lines, input) = AsyncStream.makeStream(of: Data?.self)
        // Reads block for the whole session, including during tool calls.
        Thread.detachNewThread { @Sendable in
            Self.readLines { line in
                if case .terminated = input.yield(line) { return false }
                return true
            }
            input.finish()
        }
        Task(priority: .userInitiated) {
            await serve(lines) { message in
                do { try await sink.write(message); return true }
                catch { input.finish(); return false }
            }
            finish(onEOF)
        }
    }

    private func requestID(_ value: Any?) -> AnyHashable? {
        if let string = value as? String { return string }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    private func cancel(_ request: Object) {
        guard request["jsonrpc"] as? String == "2.0", request["id"] == nil,
              request["method"] as? String == "notifications/cancelled",
              let id = requestID((request["params"] as? Object)?["requestId"]) else { return }
        calls[id]?.cancel()
    }

    /// Register before waiting for earlier frames or earlier members of a batch.
    private func register(_ message: Any?) -> [Int: Call] {
        guard let message else { return [:] }
        let items = message as? [Any] ?? [message]
        var pending = [Int: Call]()
        for (index, item) in items.enumerated() {
            guard let request = item as? Object, request["jsonrpc"] as? String == "2.0",
                  request["method"] as? String == "tools/call",
                  let id = requestID(request["id"]) else { continue }
            let call = Call(id)
            calls[id] = call
            pending[index] = call
        }
        if acceptsBatches, message is [Any] {
            for case let item as Object in items { cancel(item) }
        }
        return pending
    }

    /// Requests run one at a time in arrival order. Only ping and cancellation
    /// are handled while a tool call is still running.
    func serve(_ lines: AsyncStream<Data?>, write: @escaping @MainActor @Sendable (Data) async -> Bool) async {
        var last: Task<Void, Never>?
        for await line in lines {
            guard !disconnected else { break }
            let (message, refusal) = decode(line)
            let request = message as? Object, method = request?["method"] as? String, id = request?["id"]
            if let message, id != nil, method == "ping" {
                if let response = await answer(message), !(await write(response)) { disconnected = true }
                continue
            }
            if let request, id == nil, method == "notifications/cancelled" {
                cancel(request)
                continue
            }
            let pending = register(message)
            let previous = last
            let task = Task {
                _ = await previous?.value
                defer {
                    for call in pending.values where calls[call.id] === call { calls[call.id] = nil }
                }
                guard !disconnected, !Task.isCancelled else { return }
                var response = refusal
                if let message { response = await reply(to: message, pending: pending) }
                guard !Task.isCancelled, let response else { return }
                if !(await write(response)) { disconnected = true }
            }
            last = task
        }
        _ = await last?.value
    }

    private func finish(_ onEOF: @MainActor () -> Void) {
        subscribed = false
        writer = nil
        onEOF()
    }

    nonisolated private static func readLines(consume: (Data?) -> Bool) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var line = Data()
        var oversized = false
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            var start = 0
            for end in 0..<count where buffer[end] == 10 {
                if !oversized && line.count + end - start <= messageLimit {
                    line.append(contentsOf: buffer[start..<end])
                    if !line.isEmpty, !consume(line) { return }
                } else if !consume(nil) {
                    return
                }
                line.removeAll(keepingCapacity: true)
                oversized = false
                start = end + 1
            }
            if !oversized && line.count + count - start <= messageLimit {
                line.append(contentsOf: buffer[start..<count])
            } else {
                oversized = true
            }
        }
    }

    func respond(to line: Data?) async -> Data? {
        let (message, refusal) = decode(line)
        guard let message else { return refusal }
        return await reply(to: message)
    }

    private func decode(_ line: Data?) -> (message: Any?, refusal: Data?) {
        guard let line else { return (nil, failure(-32700, "MCP request exceeds 8 MiB.", id: NSNull())) }
        do { return (try JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed), nil) }
        catch { return (nil, failure(-32700, "Invalid JSON.", id: NSNull())) }
    }

    // MCP 2025-03-26 requires servers to accept batches. Other versions do not have them.
    private func reply(to message: Any, pending: [Int: Call] = [:]) async -> Data? {
        guard let batch = message as? [Any] else { return await answer(message, call: pending[0]) }
        guard acceptsBatches, !batch.isEmpty else { return await answer(message) }
        var frame = Data()
        for (index, item) in batch.enumerated() {
            guard let response = await answer(item, call: pending[index]) else { continue }
            frame.append(frame.isEmpty ? 0x5B : 0x2C)
            frame.append(response)
        }
        guard !frame.isEmpty else { return nil }
        frame.append(0x5D)
        return frame
    }

    private func answer(_ item: Any, call: Call?) async -> Data? {
        guard let call else { return await answer(item) }
        guard !call.cancelled else { return nil }
        let task = Task { @MainActor () -> Data? in
            guard !Task.isCancelled else { return nil }
            return await answer(item)
        }
        call.running = task
        let response = await task.value
        call.running = nil
        return call.cancelled ? nil : response
    }

    private func answer(_ raw: Any) async -> Data? {
        guard let request = raw as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else {
            return failure(-32600, "Expected a JSON-RPC 2.0 request.", id: NSNull())
        }
        guard let id = request["id"] else {
            if method == "notifications/initialized", phase == .initializing { phase = .ready }
            return nil
        }
        guard requestID(id) != nil else {
            return failure(-32600, "Expected a string or numeric request ID.", id: NSNull())
        }
        let params = request["params"] as? Object ?? [:]
        switch method {
        case "initialize":
            guard phase == .new, let proposed = params["protocolVersion"] as? String else {
                return failure(-32602, "Expected a single initialize request with a protocol version.", id: id)
            }
            phase = .initializing
            onInitialize?(MCPClientIdentity(clientInfo: params["clientInfo"] as? Object))
            let version = Self.versions.contains(proposed) ? proposed : Self.versions[0]
            structuredOutput = version >= "2025-06-18"
            acceptsBatches = version == "2025-03-26"
            var capabilities: Object = ["tools": ["listChanged": false]]
            if requestSnapshot != nil { capabilities["resources"] = ["subscribe": true, "listChanged": false] }
            return result(["protocolVersion": version, "capabilities": capabilities,
                           "serverInfo": ["name": "MacCad", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"],
                           "instructions": instructions], id: id)
        case "ping":
            return result([:], id: id)
        default:
            guard phase == .ready else { return failure(-32002, "Initialize the MCP session first.", id: id) }
        }
        switch method {
        case "resources/list" where requestSnapshot != nil:
            return result(["resources": [["uri": Self.requestsURI, "name": "MacCad collaboration requests",
                                          "mimeType": "application/json"]]], id: id)
        case "resources/subscribe", "resources/unsubscribe", "resources/read":
            guard let requestSnapshot else { return failure(-32601, "Resources unavailable.", id: id) }
            guard params["uri"] as? String == Self.requestsURI else { return failure(-32002, "Unknown resource.", id: id) }
            if method == "resources/read" {
                guard let json = try? JSONSerialization.data(withJSONObject: ["documents": requestSnapshot()]) else {
                    return failure(-32603, "Could not read the request queue.", id: id)
                }
                return result(["contents": [["uri": Self.requestsURI, "mimeType": "application/json",
                                               "text": String(decoding: json, as: UTF8.self)]]], id: id)
            }
            subscribed = method == "resources/subscribe"
            return result([:], id: id)
        case "tools/list":
            return result(["tools": schemas], id: id)
        case "tools/call":
            guard let name = params["name"] as? String, let tool = toolsByName[name],
                  params["arguments"] == nil || params["arguments"] is Object else {
                return failure(-32602, "Expected a listed MacCad tool and an arguments object.", id: id)
            }
            let arguments = params["arguments"] as? Object ?? [:]
            guard tool.accepts(arguments) else {
                return failure(-32602, "Arguments do not match the tool's input schema.", id: id)
            }
            do {
                let response = try await invoke(name, arguments)
                let data = try response.serialized()
                var content = [["type": "text", "text": String(decoding: data, as: UTF8.self)]]
                for png in response.pngs {
                    content.append(["type": "image", "mimeType": "image/png", "data": png.base64EncodedString()])
                }
                // The text and structured forms must contain the very same object.
                // Encode large assemblies once, then embed the validated bytes. Only
                // constant delimiters are literal; Foundation escapes the ID and text.
                let header = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id])
                var frame = Data()
                frame.reserveCapacity(header.count + 64 + data.count * (structuredOutput ? 2 : 1))
                frame.append(header.dropLast())
                frame.append(contentsOf: #","result":{"content":"#.utf8)
                frame.append(try JSONSerialization.data(withJSONObject: content))
                if structuredOutput {
                    frame.append(contentsOf: #","structuredContent":"#.utf8)
                    frame.append(data)
                }
                frame.append(contentsOf: "}}".utf8)
                return frame
            } catch {
                return result(["content": [["type": "text", "text": error.localizedDescription]], "isError": true], id: id)
            }
        default:
            return failure(-32601, "Method not found.", id: id)
        }
    }

    private func result(_ payload: Object, id: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": payload])
    }

    private func failure(_ code: Int, _ message: String, id: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }
}
