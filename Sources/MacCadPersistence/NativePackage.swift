import Darwin
import Foundation
import MacCadCore
import MacCadSketch

public enum NativePackage {
    private static let manifestLimit = 32 * 1024 * 1024
    private static let payloadLimit = 256 * 1024 * 1024
    private static let requiredLimit = 1024 * 1024 * 1024

    public static func open(_ url: URL) async throws -> PartPackage {
        try await Task.detached(priority: .userInitiated) {
            try coordinated(url, writing: false) { try read($0) }
        }.value
    }

    public static func save(_ snapshot: PartPackage, to url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try write(snapshot, to: url)
        }.value
    }

    private static func read(_ url: URL) throws -> PartPackage {
        let directory = try fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        defer { close(directory) }
        let data = try boundedRead("manifest.json", from: directory, limit: manifestLimit)
        var scanner = JSONKeyScanner(bytes: Array(data))
        try scanner.validate()
        let manifest = try JSONDecoder().decode(PartManifest.self, from: data)
        let required = manifest.payloads.filter { $0.purpose == .importedBRep }
        try checkBudget(required)
        var geometry: [String: Data] = [:]
        if !required.isEmpty {
            let payloadDirectory = openat(directory, "geometry", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard payloadDirectory >= 0 else { throw posixError() }
            defer { close(payloadDirectory) }
            for payload in required {
                let name = String(payload.path.dropFirst("geometry/".count))
                let bytes = try boundedRead(name, from: payloadDirectory, limit: payloadLimit,
                                            expectedSize: payload.lengthBytes)
                guard PayloadRecord(path: payload.path, bytes: bytes).sha256 == payload.sha256 else {
                    throw SketchError.invalid("An imported geometry digest does not match the manifest.")
                }
                geometry[payload.path] = bytes
            }
        }
        // Derived geometry is disposable. This reader always recomputes it from the manifest.
        return PartPackage(manifest: manifest, geometry: geometry)
    }

    private static func write(_ snapshot: PartPackage, to url: URL) throws {
        var manifest = snapshot.manifest
        manifest.payloads.removeAll { $0.purpose == .derivedBRep }
        try manifest.validate()
        let required = manifest.payloads
        try checkBudget(required)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        guard data.count <= manifestLimit else { throw SketchError.invalid("Manifest exceeds 32 MiB.") }

        let base = url.deletingLastPathComponent().appendingPathComponent(".maccad-\(UUID())", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: base) }
        let stage = base.appendingPathComponent("package", isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        if !required.isEmpty { try files.createDirectory(at: stage.appendingPathComponent("geometry"), withIntermediateDirectories: false) }
        for payload in required {
            guard let bytes = snapshot.geometry[payload.path], bytes.count == payload.lengthBytes else {
                throw SketchError.invalid("The document is missing an imported geometry payload.")
            }
            try bytes.write(to: stage.appendingPathComponent(payload.path))
        }
        try data.write(to: stage.appendingPathComponent("manifest.json"))
        _ = try read(stage)
        try coordinated(url, writing: true) { destination in try replace(destination, with: stage) }
    }

    private static func replace(_ destination: URL, with stage: URL) throws {
        try stage.withUnsafeFileSystemRepresentation { from in
            try destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { throw CocoaError(.fileWriteInvalidFileName) }
                var info = stat()
                let flags: UInt32
                if lstat(to, &info) == 0 {
                    guard info.st_mode & S_IFMT == S_IFDIR else {
                        throw SketchError.invalid("The save destination is not a document package.")
                    }
                    try validateReplacement(destination)
                    var current = stat()
                    guard lstat(to, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino else {
                        throw SketchError.invalid("The save destination changed before replacement.")
                    }
                    flags = UInt32(RENAME_SWAP)
                } else {
                    guard errno == ENOENT else { throw posixError() }
                    flags = UInt32(RENAME_EXCL)
                }
                guard renameatx_np(AT_FDCWD, from, AT_FDCWD, to, flags) == 0 else { throw posixError() }
            }
        }
    }

    private static func validateReplacement(_ url: URL) throws {
        let existing = try read(url).manifest
        let files = FileManager.default
        let root = try files.contentsOfDirectory(atPath: url.path)
        let allowedRoot: Set<String> = ["manifest.json", "geometry", "cache", ".DS_Store"]
        guard Set(root).isSubset(of: allowedRoot) else {
            throw SketchError.invalid("The destination contains files outside the MacCad package.")
        }
        if root.contains(".DS_Store") {
            var metadata = stat()
            let metadataPath = url.appendingPathComponent(".DS_Store").path
            guard lstat(metadataPath, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
                throw SketchError.invalid("A destination package entry is not a regular file.")
            }
        }
        for name in ["geometry", "cache"] where root.contains(name) {
            let directory = url.appendingPathComponent(name, isDirectory: true)
            let fd = try fileDescriptor(directory, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            defer { close(fd) }
            var allowed = Set(existing.payloads.filter { $0.path.hasPrefix(name + "/") }
                .map { String($0.path.dropFirst(name.count + 1)) })
            allowed.insert(".DS_Store")
            let leaves = try files.contentsOfDirectory(atPath: directory.path)
            guard Set(leaves).isSubset(of: allowed) else {
                throw SketchError.invalid("The destination contains unrecognized geometry files.")
            }
            for leaf in leaves {
                var metadata = stat()
                guard fstatat(fd, leaf, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                      metadata.st_mode & S_IFMT == S_IFREG else {
                    throw SketchError.invalid("A destination package entry is not a regular file.")
                }
            }
        }
    }

    private static func coordinated<T>(_ url: URL, writing: Bool, body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator()
        if writing {
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) {
                access in result = Result { try body(access) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, error: &coordinationError) {
                access in result = Result { try body(access) }
            }
        }
        if let result { return try result.get() }
        if let coordinationError { throw coordinationError }
        throw CocoaError(.fileReadUnknown)
    }

    private static func fileDescriptor(_ url: URL, flags: Int32) throws -> Int32 {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileReadInvalidFileName) }
            let descriptor = Darwin.open(path, flags)
            guard descriptor >= 0 else { throw posixError() }
            return descriptor
        }
    }

    private static func boundedRead(_ name: String, from directory: Int32, limit: Int,
                                    expectedSize: Int? = nil) throws -> Data {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit,
              expectedSize.map({ $0 == info.st_size }) ?? true else {
            throw SketchError.invalid("A package entry is invalid or exceeds its declared size limit.")
        }
        let count = Int(info.st_size)
        guard let result = try handle.read(upToCount: count + 1), result.count == count else {
            throw SketchError.invalid("A package entry changed while it was being read.")
        }
        return result
    }

    private static func checkBudget(_ records: [PayloadRecord]) throws {
        var total = 0
        for record in records {
            guard record.lengthBytes <= payloadLimit else { throw SketchError.invalid("A required payload exceeds 256 MiB.") }
            total += record.lengthBytes
            guard total <= requiredLimit else { throw SketchError.invalid("Required geometry exceeds 1 GiB.") }
        }
    }

    private static func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}

/// Foundation's decoder handles the wire schema. This pass rejects duplicate decoded object keys.
private struct JSONKeyScanner {
    let bytes: [UInt8]
    private var index = 0
    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func validate() throws {
        try value(depth: 0)
        whitespace()
        guard index == bytes.count else { throw invalid }
    }

    private var invalid: SketchError { .invalid("Malformed native document JSON.") }
    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }
    private mutating func whitespace() {
        while let byte = current, byte == 32 || byte == 9 || byte == 13 || byte == 10 { index += 1 }
    }
    private mutating func consume(_ byte: UInt8) -> Bool {
        whitespace()
        guard current == byte else { return false }
        index += 1
        return true
    }
    private mutating func string() throws -> Range<Int> {
        let start = index
        guard current == 34 else { throw invalid }
        index += 1
        while let byte = current {
            index += 1
            if byte == 34 { return start..<index }
            if byte == 92 {
                guard index < bytes.count else { throw invalid }
                index += 1
            } else if byte < 32 { throw invalid }
        }
        throw invalid
    }

    private mutating func value(depth: Int) throws {
        guard depth < 64 else { throw invalid }
        whitespace()
        switch current {
        case 123:
            index += 1
            if consume(125) { return }
            var keys: Set<String> = []
            repeat {
                whitespace()
                let range = try string()
                let key = try JSONDecoder().decode(String.self, from: Data(bytes[range]))
                guard keys.insert(key).inserted else { throw SketchError.invalid("Duplicate manifest field.") }
                guard consume(58) else { throw invalid }
                try value(depth: depth + 1)
            } while consume(44)
            guard consume(125) else { throw invalid }
        case 91:
            index += 1
            if consume(93) { return }
            repeat { try value(depth: depth + 1) } while consume(44)
            guard consume(93) else { throw invalid }
        case 34:
            _ = try string()
        default:
            let start = index
            while let byte = current, byte > 32, ![44, 93, 125].contains(byte) { index += 1 }
            guard start != index else { throw invalid }
        }
    }
}
