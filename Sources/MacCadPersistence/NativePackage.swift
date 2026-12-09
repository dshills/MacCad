import CryptoKit
import Darwin
import Foundation
import OSLog
import MacCadCore
import MacCadSketch

public enum NativePackage {
    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    private static let manifestLimit = 32 * 1024 * 1024

    public struct Generation: Codable, Equatable, Sendable {
        public let device: Int32
        public let inode: UInt64
        let manifestDigest: String
        let seconds: Int
        let nanoseconds: Int
    }

    public struct Conflict: LocalizedError, Sendable {
        public var errorDescription: String? { "The saved document changed, moved, or was removed." }
    }

    struct StagedPackageChanged: LocalizedError, Sendable {
        var errorDescription: String? { "The staged document changed before it could be saved." }
    }

    private struct InvalidRequiredGeometry: LocalizedError, Sendable {
        let detail: String
        var errorDescription: String? { detail }
    }

    private struct FileVersion: Equatable {
        let device: dev_t
        let inode: ino_t
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ metadata: stat) {
            device = metadata.st_dev
            inode = metadata.st_ino
            changedSeconds = metadata.st_ctimespec.tv_sec
            changedNanoseconds = metadata.st_ctimespec.tv_nsec
        }
    }

    private struct ReplacementVersion {
        let package: FileVersion
        let manifest: FileVersion
        let directories: [String: FileVersion]
        let payloads: [String: FileVersion]
    }

    public enum Expectation: Sendable {
        case unchecked, absent, matching(Generation)
    }

    public static func open(_ url: URL) async throws -> PartPackage { try await load(url).package }

    public static func load(_ url: URL) async throws -> (package: PartPackage, generation: Generation) {
        try await Task.detached(priority: .userInitiated) {
            let span = Self.performance.beginInterval("Native package read", id: Self.performance.makeSignpostID())
            defer { Self.performance.endInterval("Native package read", span) }
            return try coordinated(url, writing: false) { access in
                let before = try generation(access)
                let package = try read(access)
                guard try generation(access) == before else { throw Conflict() }
                return (package, before)
            }
        }.value
    }

    public static func observedGeneration(at url: URL) async throws -> Generation? {
        try await Task.detached(priority: .utility) {
            try coordinated(url, writing: false) { access in
                guard let generation = try generationIfPresent(access) else { return nil }
                return generation
            }
        }.value
    }

    static func matchesRecoverySource(at url: URL, expected: Generation) async throws -> Bool {
        try await Task.detached(priority: .utility) {
            try coordinated(url, writing: false) { access in
                guard try generationIfPresent(access) == expected else { return false }
                let version = try validateReplacement(access)
                return try generation(access) == expected && matchesReplacementVersion(version, at: access)
            }
        }.value
    }

    enum WriteStage: String, Sendable { case staged, beforeReplacement, afterReplacement }

    @discardableResult
    public static func save(_ snapshot: PartPackage, to url: URL, expecting: Expectation = .unchecked) async throws -> Generation {
        try await save(snapshot, to: url, expecting: expecting, checkpoint: nil)
    }

    static func save(_ snapshot: PartPackage, to url: URL, expecting: Expectation = .unchecked,
                     checkpoint: (@Sendable (WriteStage) throws -> Void)?) async throws -> Generation {
        let operation = Task.detached(priority: .userInitiated) {
            try write(snapshot, to: url, expecting: expecting, checkpoint: checkpoint)
        }
        return try await withTaskCancellationHandler {
            try await operation.value
        } onCancel: {
            operation.cancel()
        }
    }

    private static func generation(_ url: URL) throws -> Generation {
        let directory = try fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        defer { close(directory) }
        var info = stat(), manifest = stat()
        guard fstat(directory, &info) == 0,
              fstatat(directory, "manifest.json", &manifest, AT_SYMLINK_NOFOLLOW) == 0 else { throw posixError() }
        let data = try boundedRead("manifest.json", from: directory, limit: manifestLimit)
        return Generation(device: info.st_dev, inode: info.st_ino,
                          manifestDigest: manifestDigest(data),
                          seconds: manifest.st_mtimespec.tv_sec, nanoseconds: manifest.st_mtimespec.tv_nsec)
    }

    private static func manifestDigest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func generationIfPresent(_ url: URL) throws -> Generation? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        return try generation(url)
    }

    private static func read(_ url: URL) throws -> PartPackage {
        let directory = try fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        defer { close(directory) }
        let manifest = try readManifest(from: directory)
        let required = manifest.payloads.filter { $0.purpose == .importedBRep }
        let geometry = try readRequiredGeometry(required, from: directory)
        // Derived geometry is disposable. This reader always recomputes it from the manifest.
        return PartPackage(manifest: manifest, geometry: geometry)
    }

    private static func readManifest(from directory: Int32) throws -> PartManifest {
        let data = try boundedRead("manifest.json", from: directory, limit: manifestLimit)
        var scanner = JSONKeyScanner(bytes: Array(data))
        try scanner.validate()
        return try JSONDecoder().decode(PartManifest.self, from: data)
    }

    private static func readRequiredGeometry(_ required: [PayloadRecord], from directory: Int32) throws -> [String: Data] {
        guard !required.isEmpty else { return [:] }
        var geometry: [String: Data] = [:]
        do {
            let payloadDirectory = openat(directory, "geometry", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard payloadDirectory >= 0 else { throw posixError() }
            defer { close(payloadDirectory) }
            for payload in required {
                let name = String(payload.path.dropFirst("geometry/".count))
                let bytes = try boundedRead(name, from: payloadDirectory, limit: ImportedGeometryBudget.maximumPayloadBytes,
                                            expectedSize: payload.lengthBytes)
                guard PayloadRecord(path: payload.path, bytes: bytes).sha256 == payload.sha256 else {
                    throw SketchError.invalid("An imported geometry digest does not match the manifest.")
                }
                geometry[payload.path] = bytes
            }
        } catch let failure as SketchError {
            throw InvalidRequiredGeometry(detail: failure.localizedDescription)
        } catch let failure as NSError where failure.domain == NSPOSIXErrorDomain &&
            [Int(ENOENT), Int(ENOTDIR), Int(ELOOP)].contains(failure.code) {
            throw InvalidRequiredGeometry(detail: "A required imported geometry file is missing or invalid.")
        }
        return geometry
    }

    static func write(_ snapshot: PartPackage, to url: URL, expecting: Expectation,
                      checkpoint: (@Sendable (WriteStage) throws -> Void)? = nil) throws -> Generation {
        try Task.checkCancellation()
        var manifest = snapshot.manifest
        manifest.payloads.removeAll { $0.purpose == .derivedBRep }
        try manifest.validate()
        let required = manifest.payloads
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
            try Task.checkCancellation()
            guard let bytes = snapshot.geometry[payload.path], bytes.count == payload.lengthBytes else {
                throw SketchError.invalid("The document is missing an imported geometry payload.")
            }
            try bytes.write(to: stage.appendingPathComponent(payload.path))
        }
        try data.write(to: stage.appendingPathComponent("manifest.json"))
        let stagedVersion = try validateReplacement(stage)
        let stagedGeneration = try generation(stage)
        guard stagedGeneration.manifestDigest == manifestDigest(data) else { throw StagedPackageChanged() }
        try checkpoint?(.staged)
        try coordinated(url, writing: true) { destination in
            try replace(destination, with: stage, stagedVersion: stagedVersion, expecting: expecting, checkpoint: checkpoint)
        }
        try? checkpoint?(.afterReplacement)
        return stagedGeneration
    }

    private static func replace(_ destination: URL, with stage: URL, stagedVersion: ReplacementVersion, expecting: Expectation,
                                checkpoint: (@Sendable (WriteStage) throws -> Void)?) throws {
        try stage.withUnsafeFileSystemRepresentation { from in
            try destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { throw CocoaError(.fileWriteInvalidFileName) }
                var info = stat()
                let exists = lstat(to, &info) == 0
                if !exists, errno != ENOENT { throw posixError() }
                if case .matching(let expected) = expecting {
                    guard exists, info.st_dev == expected.device, info.st_ino == expected.inode,
                          (try? generation(destination)) == expected else { throw Conflict() }
                }
                if case .absent = expecting, exists { throw Conflict() }
                let flags: UInt32
                let version: ReplacementVersion?
                if exists {
                    guard info.st_mode & S_IFMT == S_IFDIR else {
                        throw SketchError.invalid("The save destination is not a document package.")
                    }
                    do { version = try validateReplacement(destination) }
                    catch let failure as InvalidRequiredGeometry {
                        // Imported geometry can change independently of the manifest generation.
                        guard case .matching = expecting else { throw failure }
                        throw Conflict()
                    }
                    var current = stat()
                    guard lstat(to, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino else {
                        throw SketchError.invalid("The save destination changed before replacement.")
                    }
                    flags = UInt32(RENAME_SWAP)
                } else {
                    flags = UInt32(RENAME_EXCL)
                    version = nil
                }
                try checkpoint?(.beforeReplacement)
                switch expecting {
                case .unchecked: break
                case .absent: guard !exists else { throw Conflict() }
                case .matching(let expected):
                    guard exists, (try? generation(destination)) == expected else { throw Conflict() }
                }
                if let version, !matchesReplacementVersion(version, at: destination) { throw Conflict() }
                guard matchesReplacementVersion(stagedVersion, at: stage) else { throw StagedPackageChanged() }
                try Task.checkCancellation()
                guard renameatx_np(AT_FDCWD, from, AT_FDCWD, to, flags) == 0 else { throw posixError() }
            }
        }
    }

    private static func validateReplacement(_ url: URL) throws -> ReplacementVersion {
        let package = try fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        defer { close(package) }
        var packageMetadata = stat()
        guard fstat(package, &packageMetadata) == 0 else { throw posixError() }
        guard let manifest = regularFileVersion("manifest.json", in: package) else {
            throw SketchError.invalid("A package manifest is missing or is not a regular file.")
        }
        let existing = try readManifest(from: package)
        let required = existing.payloads.filter { $0.purpose == .importedBRep }
        let requiredNames = required.map { String($0.path.dropFirst("geometry/".count)) }
        // Capture metadata before hashing. The final check can detect changes without reading payloads twice.
        let payloads = payloadVersions(requiredNames, in: package)
        _ = try readRequiredGeometry(required, from: package)
        guard let payloads else {
            throw InvalidRequiredGeometry(detail: "A required imported geometry file changed during validation.")
        }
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
        var directories: [String: FileVersion] = [:]
        for name in ["geometry", "cache"] where root.contains(name) {
            let directory = url.appendingPathComponent(name, isDirectory: true)
            let fd = try fileDescriptor(directory, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            defer { close(fd) }
            var directoryMetadata = stat()
            guard fstat(fd, &directoryMetadata) == 0 else { throw posixError() }
            directories[name] = FileVersion(directoryMetadata)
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
        return ReplacementVersion(package: FileVersion(packageMetadata), manifest: manifest,
                                  directories: directories, payloads: payloads)
    }

    private static func matchesReplacementVersion(_ expected: ReplacementVersion, at url: URL) -> Bool {
        guard let package = try? fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) else { return false }
        defer { close(package) }
        guard regularFileVersion("manifest.json", in: package) == expected.manifest,
              payloadVersions(expected.payloads.keys, in: package) == expected.payloads else { return false }
        // Directory change times fence additions and renames without another directory listing or payload read.
        for (name, version) in expected.directories {
            var metadata = stat()
            guard fstatat(package, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                  metadata.st_mode & S_IFMT == S_IFDIR, FileVersion(metadata) == version else { return false }
        }
        var metadata = stat()
        return lstat(url.path, &metadata) == 0 && metadata.st_mode & S_IFMT == S_IFDIR &&
            FileVersion(metadata) == expected.package
    }

    private static func payloadVersions(_ names: some Collection<String>, in package: Int32) -> [String: FileVersion]? {
        guard !names.isEmpty else { return [:] }
        let geometry = openat(package, "geometry", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard geometry >= 0 else { return nil }
        defer { close(geometry) }
        var versions: [String: FileVersion] = [:]
        for name in names {
            guard let version = regularFileVersion(name, in: geometry) else { return nil }
            versions[name] = version
        }
        return versions
    }

    private static func regularFileVersion(_ name: String, in directory: Int32) -> FileVersion? {
        var metadata = stat()
        guard fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
              metadata.st_mode & S_IFMT == S_IFREG else { return nil }
        return FileVersion(metadata)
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
        guard fstat(descriptor, &info) == 0 else { throw posixError() }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            throw SketchError.invalid("A package entry is empty or is not a regular file.")
        }
        guard info.st_size <= limit else {
            throw SketchError.invalid(name == "manifest.json" ? "Manifest exceeds 32 MiB." : "A required payload exceeds 256 MiB.")
        }
        guard expectedSize.map({ $0 == info.st_size }) ?? true else {
            throw SketchError.invalid("A required payload size does not match its manifest record.")
        }
        let count = Int(info.st_size)
        guard let result = try handle.read(upToCount: count + 1), result.count == count else {
            throw SketchError.invalid("A package entry changed while it was being read.")
        }
        return result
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
