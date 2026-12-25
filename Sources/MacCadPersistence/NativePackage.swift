import CryptoKit
import Darwin
import Foundation
import OSLog
import os
import MacCadCore
import MacCadSketch

struct FileVersion: Equatable {
    let device: dev_t, inode: ino_t, changedSeconds: Int, changedNanoseconds: Int

    init(_ metadata: stat) {
        device = metadata.st_dev; inode = metadata.st_ino
        changedSeconds = metadata.st_ctimespec.tv_sec; changedNanoseconds = metadata.st_ctimespec.tv_nsec
    }

    static func atPath(_ path: UnsafePointer<CChar>) throws -> FileVersion? {
        var metadata = stat()
        guard lstat(path, &metadata) == 0 else { if errno == ENOENT { return nil }; throw posixError() }
        return FileVersion(metadata)
    }

    static func regular(_ name: String, in directory: Int32) -> FileVersion? {
        var metadata = stat()
        guard fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0, metadata.st_mode & S_IFMT == S_IFREG else { return nil }
        return FileVersion(metadata)
    }
}

func posixError(_ code: Int32 = errno) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }

func coordinate<T>(_ url: URL, writing: Bool, using coordinator: NSFileCoordinator = NSFileCoordinator(),
                   body: (URL) throws -> T) throws -> T {
    var coordinationError: NSError?
    var result: Result<T, Error>?
    if writing {
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { access in
            result = Result { try body(access) }
        }
    } else {
        coordinator.coordinate(readingItemAt: url, error: &coordinationError) { access in
            result = Result { try body(access) }
        }
    }
    if let result { return try result.get() }
    if let coordinationError { throw coordinationError }
    throw CocoaError(.fileReadUnknown)
}

func makeStagingDirectory(beside url: URL) throws -> URL {
    let staging = url.deletingLastPathComponent().appendingPathComponent(".maccad-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
    return staging
}

/// Moves a staged item to an absent destination and returns zero or an errno value. Volumes without
/// RENAME_EXCL claim the name with an exclusive create, then rename over that empty placeholder.
func installExclusively(_ source: UnsafePointer<CChar>, at target: UnsafePointer<CChar>,
                        flaggedRename: (UnsafePointer<CChar>, UnsafePointer<CChar>, UInt32) -> Int32 = {
                            renameatx_np(AT_FDCWD, $0, AT_FDCWD, $1, $2)
                        }) -> Int32 {
    guard flaggedRename(source, target, UInt32(RENAME_EXCL)) != 0 else { return 0 }
    let failure = errno
    guard failure == ENOTSUP else { return failure }
    var staged = stat()
    guard lstat(source, &staged) == 0 else { return errno }
    if staged.st_mode & S_IFMT == S_IFDIR {
        guard mkdir(target, 0o700) == 0 else { return errno }
        // Both calls refuse a directory with contents, so another writer's package survives.
        guard rename(source, target) == 0 else {
            let code = errno
            rmdir(target)
            return code
        }
        return 0
    }
    let placeholder = Darwin.open(target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard placeholder >= 0 else { return errno }
    close(placeholder)
    func isPlaceholder() -> Bool {
        var claimed = stat()
        return lstat(target, &claimed) == 0 && claimed.st_mode & S_IFMT == S_IFREG && claimed.st_size == 0
    }
    guard isPlaceholder() else { return EEXIST }
    guard rename(source, target) == 0 else {
        let code = errno
        if isPlaceholder() { unlink(target) }
        return code
    }
    return 0
}

enum BoundedReadError: Error {
    case statFailed(Int32), notRegularOrEmpty, exceedsLimit, sizeMismatch, changedDuringRead
}

func inspectRegularFile(descriptor: Int32, limit: Int, expectedSize: Int? = nil) throws -> stat {
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { throw BoundedReadError.statFailed(errno) }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { throw BoundedReadError.notRegularOrEmpty }
    guard info.st_size <= limit else { throw BoundedReadError.exceedsLimit }
    guard expectedSize.map({ $0 == info.st_size }) ?? true else { throw BoundedReadError.sizeMismatch }
    return info
}

func readBoundedRegularFile(descriptor: Int32, limit: Int, expectedSize: Int? = nil) throws -> (data: Data, info: stat) {
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    let info = try inspectRegularFile(descriptor: descriptor, limit: limit, expectedSize: expectedSize)
    let count = Int(info.st_size)
    guard let result = try handle.read(upToCount: count + 1), result.count == count else {
        throw BoundedReadError.changedDuringRead
    }
    return (result, info)
}

public enum NativePackage {
    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    private static let manifestLimit = PartManifest.maximumManifestBytes

    public struct Generation: Codable, Equatable, Sendable {
        public let device: Int32; public let inode: UInt64
        let manifestDigest: String; let seconds, nanoseconds: Int
    }

    public struct Conflict: LocalizedError, Sendable {
        public var errorDescription: String? { "The saved document changed, moved, or was removed." }
    }
    struct StagedPackageChanged: LocalizedError, Sendable {
        var errorDescription: String? { "The staged document changed before it could be saved." }
    }
    private struct InvalidRequiredGeometry: LocalizedError, Sendable {
        let detail: String; var errorDescription: String? { detail }
    }
    private struct ReplacementVersion {
        let package, manifest: FileVersion; let directories, payloads: [String: FileVersion]
    }
    public enum Expectation: Sendable { case unchecked, absent, matching(Generation) }

    public static func open(_ url: URL) async throws -> PartPackage { try await load(url).package }

    private struct ManifestSnapshot {
        let device: dev_t, inode: ino_t, size: off_t, mtimeSec: Int, mtimeNsec: Int, ctimeSec: Int, ctimeNsec: Int

        init(_ info: stat) {
            device = info.st_dev; inode = info.st_ino; size = info.st_size
            mtimeSec = info.st_mtimespec.tv_sec; mtimeNsec = info.st_mtimespec.tv_nsec
            ctimeSec = info.st_ctimespec.tv_sec; ctimeNsec = info.st_ctimespec.tv_nsec
        }

        func matches(_ info: stat) -> Bool {
            info.st_mode & S_IFMT == S_IFREG && info.st_dev == device && info.st_ino == inode && info.st_size == size
                && info.st_mtimespec.tv_sec == mtimeSec && info.st_mtimespec.tv_nsec == mtimeNsec
                && info.st_ctimespec.tv_sec == ctimeSec && info.st_ctimespec.tv_nsec == ctimeNsec
        }
    }

    // Remember only the digests of successfully decoded manifests without external files.
    // Every replacement still reads the bytes and checks directory contents and file versions.
    private static let payloadFreeDigests = OSAllocatedUnfairLock(initialState: [String]())

    private static func rememberPayloadFree(_ digest: String) {
        payloadFreeDigests.withLock { entries in
            guard !entries.contains(digest) else { return }
            if entries.count >= 32 { entries.removeFirst() }
            entries.append(digest)
        }
    }

    private static func readOffThread<T: Sendable>(priority: TaskPriority,
                                                   _ read: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let operation = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try read()
        }
        return try await withTaskCancellationHandler {
            let value = try await operation.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            operation.cancel()
        }
    }

    public static func load(_ url: URL) async throws -> (package: PartPackage, generation: Generation) {
        try await readOffThread(priority: .userInitiated) {
            let span = Self.performance.beginInterval("Native package read", id: Self.performance.makeSignpostID())
            defer { Self.performance.endInterval("Native package read", span) }
            return try coordinate(url, writing: false) { access in
                let (package, before, snapshot) = try readWithSnapshot(access)
                if !matchesManifestSnapshot(snapshot, packageDevice: before.device, packageInode: before.inode, at: access) {
                    guard try generation(access) == before else { throw Conflict() }
                }
                return (package, before)
            }
        }
    }

    private static func matchesManifestSnapshot(_ snapshot: ManifestSnapshot, packageDevice: Int32,
                                                packageInode: UInt64, at url: URL) -> Bool {
        guard let directory = try? fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) else { return false }
        defer { close(directory) }
        var info = stat(), manifest = stat()
        guard fstat(directory, &info) == 0, info.st_dev == packageDevice, info.st_ino == packageInode,
              fstatat(directory, "manifest.json", &manifest, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        return snapshot.matches(manifest)
    }

    public static func observedGeneration(at url: URL) async throws -> Generation? {
        try await readOffThread(priority: .utility) {
            try coordinate(url, writing: false) { access in
                try generationIfPresent(access)
            }
        }
    }

    static func matchesRecoverySource(at url: URL, expected: Generation) async throws -> Bool {
        try await readOffThread(priority: .utility) {
            try coordinate(url, writing: false) { access in
                guard try generationIfPresent(access) == expected else { return false }
                let (version, _) = try validateReplacement(access)
                return try generation(access) == expected && matchesReplacementVersion(version, at: access)
            }
        }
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
        var info = stat()
        guard fstat(directory, &info) == 0 else { throw posixError() }
        let (data, manifest) = try boundedReadWithStat("manifest.json", from: directory, limit: manifestLimit)
        return Generation(device: info.st_dev, inode: info.st_ino,
                          manifestDigest: hexDigest(SHA256.hash(data: data)),
                          seconds: manifest.st_mtimespec.tv_sec, nanoseconds: manifest.st_mtimespec.tv_nsec)
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    static func hexDigest(_ digest: SHA256.Digest) -> String {
        var out = [UInt8]()
        out.reserveCapacity(64)
        for byte in digest {
            out.append(hexDigits[Int(byte >> 4)])
            out.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func generationIfPresent(_ url: URL) throws -> Generation? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        return try generation(url)
    }

    private static func readWithSnapshot(_ url: URL) throws -> (package: PartPackage, generation: Generation, snapshot: ManifestSnapshot) {
        let directory = try fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0 else { throw posixError() }
        let (manifest, data, manifestInfo) = try readManifestWithMetadata(from: directory)
        let before = Generation(device: info.st_dev, inode: info.st_ino,
                                manifestDigest: hexDigest(SHA256.hash(data: data)),
                                seconds: manifestInfo.st_mtimespec.tv_sec,
                                nanoseconds: manifestInfo.st_mtimespec.tv_nsec)
        if manifest.payloads.isEmpty { rememberPayloadFree(before.manifestDigest) }
        return (try package(manifest, directory), before, ManifestSnapshot(manifestInfo))
    }

    /// The signed example gallery is immutable. Decode directly in memory
    /// without creating a scratch project or tracking a save generation.
    public static func bundledExample(at url: URL, manifestData: Data) throws -> PartPackage {
        let directory = try fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        defer { close(directory) }
        return try package(decodeManifest(manifestData), directory)
    }

    private static func package(_ manifest: PartManifest, _ directory: Int32) throws -> PartPackage {
        let required = manifest.payloads.filter { $0.purpose == .importedBRep }
        return PartPackage(manifest: manifest, geometry: try readRequiredGeometry(required, from: directory))
    }

    private static func encodeManifest(_ snapshot: PartPackage) throws -> (data: Data, payloads: [PayloadRecord]) {
        try Task.checkCancellation()
        var manifest = snapshot.manifest
        manifest.payloads.removeAll { $0.purpose == .derivedBRep }
        try manifest.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        guard data.count <= manifestLimit else { throw SketchError.invalid("Manifest exceeds 32 MiB.") }
        return (data, manifest.payloads)
    }

    /// Validates and serializes a package in memory for archive embedding without disk round-trips.
    static func encodeForArchive(_ snapshot: PartPackage) throws -> (manifest: Data, payloads: [(path: String, data: Data)]) {
        let (data, required) = try encodeManifest(snapshot)
        var payloads = [(path: String, data: Data)]()
        payloads.reserveCapacity(required.count)
        for payload in required {
            try Task.checkCancellation()
            guard let bytes = snapshot.geometry[payload.path], bytes.count == payload.lengthBytes else {
                throw SketchError.invalid("The document is missing an imported geometry payload.")
            }
            guard hexDigest(SHA256.hash(data: bytes)) == payload.sha256 else {
                throw SketchError.invalid("An imported geometry digest does not match the manifest.")
            }
            payloads.append((payload.path, bytes))
        }
        return (data, payloads)
    }

    private static func readManifestWithMetadata(from directory: Int32) throws -> (manifest: PartManifest, data: Data, info: stat) {
        let (data, info) = try boundedReadWithStat("manifest.json", from: directory, limit: manifestLimit)
        return (try decodeManifest(data), data, info)
    }

    private static func decodeManifest(_ data: Data) throws -> PartManifest {
        guard data.count <= manifestLimit else { throw SketchError.invalid("Manifest exceeds 32 MiB.") }
        try Task.checkCancellation()
        try JSONKeyScanner.validate(data)
        try Task.checkCancellation()
        return try JSONDecoder().decode(PartManifest.self, from: data)
    }

    private static func readRequiredGeometry(_ required: [PayloadRecord], from directory: Int32,
                                             retainData: Bool = true) throws -> [String: Data] {
        guard !required.isEmpty else { return [:] }
        var geometry: [String: Data] = [:]
        var chunk = retainData ? [] : [UInt8](repeating: 0, count: 64 * 1024)
        do {
            let payloadDirectory = openat(directory, "geometry", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard payloadDirectory >= 0 else { throw posixError() }
            defer { close(payloadDirectory) }
            for payload in required {
                try Task.checkCancellation()
                let name = String(payload.path.dropFirst("geometry/".count))
                let digest: String
                if retainData {
                    let bytes = try boundedReadWithStat(name, from: payloadDirectory,
                                                        limit: ImportedGeometryBudget.maximumPayloadBytes,
                                                        expectedSize: payload.lengthBytes).data
                    digest = hexDigest(SHA256.hash(data: bytes))
                    geometry[payload.path] = bytes
                } else {
                    digest = try streamHashPayload(name, from: payloadDirectory,
                                                   expectedSize: payload.lengthBytes, buffer: &chunk)
                }
                guard digest == payload.sha256 else {
                    throw SketchError.invalid("An imported geometry digest does not match the manifest.")
                }
            }
        } catch let failure as SketchError {
            throw InvalidRequiredGeometry(detail: failure.localizedDescription)
        } catch let failure as NSError where failure.domain == NSPOSIXErrorDomain &&
            [Int(ENOENT), Int(ENOTDIR), Int(ELOOP)].contains(failure.code) {
            throw InvalidRequiredGeometry(detail: "A required imported geometry file is missing or invalid.")
        }
        return geometry
    }

    private static func streamHashPayload(_ name: String, from directory: Int32, expectedSize: Int,
                                          buffer: inout [UInt8]) throws -> String {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw posixError() }
        defer { close(descriptor) }
        let info = try mapBoundedReadError(name: name) {
            try inspectRegularFile(descriptor: descriptor, limit: ImportedGeometryBudget.maximumPayloadBytes,
                                   expectedSize: expectedSize)
        }
        let expected = Int(info.st_size)
        var hasher = SHA256()
        var total = 0
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while true {
                let count = Darwin.read(descriptor, base, raw.count)
                if count > 0 {
                    total += count
                    guard total <= expected else { throw SketchError.invalid("A package entry changed while it was being read.") }
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                } else if count == 0 { break }
                else if errno != EINTR { throw posixError() }
            }
        }
        guard total == expected else { throw SketchError.invalid("A package entry changed while it was being read.") }
        return hexDigest(hasher.finalize())
    }

    static func write(_ snapshot: PartPackage, to url: URL, expecting: Expectation,
                      checkpoint: (@Sendable (WriteStage) throws -> Void)? = nil) throws -> Generation {
        let (data, required) = try encodeManifest(snapshot)

        let base = try makeStagingDirectory(beside: url)
        let files = FileManager.default
        defer { try? files.removeItem(at: base) }
        let stage = base.appendingPathComponent("package", isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        if !required.isEmpty {
            try files.createDirectory(at: stage.appendingPathComponent("geometry"), withIntermediateDirectories: false)
        }
        for payload in required {
            try Task.checkCancellation()
            guard let bytes = snapshot.geometry[payload.path], bytes.count == payload.lengthBytes else {
                throw SketchError.invalid("The document is missing an imported geometry payload.")
            }
            let file = stage.appendingPathComponent(payload.path)
            try bytes.write(to: file)
            try synchronize(file)
        }
        let manifestFile = stage.appendingPathComponent("manifest.json")
        try data.write(to: manifestFile)
        try synchronize(manifestFile)
        if case .absent = expecting {} else { preserveMetadata(of: url, on: stage) }
        if !required.isEmpty { try? synchronize(stage.appendingPathComponent("geometry")) }
        try? synchronize(stage)
        let (stagedVersion, stagedGeneration) = try validateReplacement(stage, captureGeneration: true)
        guard let stagedGeneration, stagedGeneration.manifestDigest == hexDigest(SHA256.hash(data: data)) else {
            throw StagedPackageChanged()
        }
        try checkpoint?(.staged)
        try coordinate(url, writing: true) { destination in
            try replace(destination, with: stage, stagedVersion: stagedVersion, expecting: expecting, checkpoint: checkpoint)
            // Record the rename before cleanup deletes the previous package.
            try? synchronize(destination.deletingLastPathComponent())
        }
        try? checkpoint?(.afterReplacement)
        return stagedGeneration
    }

    /// Flushes staged bytes so a power loss cannot keep the replacement but lose its contents.
    private static func synchronize(_ url: URL) throws {
        let descriptor = try fileDescriptor(url, flags: O_RDONLY)
        defer { close(descriptor) }
        guard fcntl(descriptor, F_BARRIERFSYNC) == -1 else { return }
        while fsync(descriptor) != 0 {
            let failure = errno
            if failure == EINTR { continue }
            // Some volumes do not support flushing a descriptor.
            guard failure == EINVAL || failure == ENOTSUP else { throw posixError(failure) }
            return
        }
    }

    /// A save installs a new directory. Carry over the tags, access list, permissions and creation
    /// date of the package it replaces. A volume that cannot store them must not block the save.
    private static func preserveMetadata(of previous: URL, on stage: URL) {
        let files = FileManager.default
        guard let attributes = try? files.attributesOfItem(atPath: previous.path),
              attributes[.type] as? FileAttributeType == .typeDirectory else { return }
        previous.withUnsafeFileSystemRepresentation { from in
            stage.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return }
                _ = copyfile(from, to, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR | COPYFILE_NOFOLLOW))
            }
        }
        var kept: [FileAttributeKey: Any] = [:]
        if let permissions = attributes[.posixPermissions] as? NSNumber {
            // The owner needs access to finish this save and the next one.
            kept[.posixPermissions] = (permissions.intValue & 0o777) | 0o700
        }
        if let created = attributes[.creationDate] as? Date { kept[.creationDate] = created }
        try? files.setAttributes(kept, ofItemAtPath: stage.path)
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
                let version: ReplacementVersion?
                if exists {
                    guard info.st_mode & S_IFMT == S_IFDIR else {
                        throw SketchError.invalid("The save destination is not a document package.")
                    }
                    do { version = try validateReplacement(destination).version }
                    catch let failure as InvalidRequiredGeometry {
                        // Imported geometry can change independently of the manifest generation.
                        guard case .matching = expecting else { throw failure }
                        throw Conflict()
                    }
                    var current = stat()
                    guard lstat(to, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino else {
                        throw SketchError.invalid("The save destination changed before replacement.")
                    }
                } else {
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
                if exists {
                    guard renameatx_np(AT_FDCWD, from, AT_FDCWD, to, UInt32(RENAME_SWAP)) == 0 else { throw posixError() }
                } else {
                    let code = installExclusively(from, at: to)
                    guard code == 0 else { throw posixError(code) }
                }
            }
        }
    }

    private static func validateReplacement(_ url: URL, captureGeneration: Bool = false)
        throws -> (version: ReplacementVersion, generation: Generation?) {
        let package = try fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        defer { close(package) }
        var packageMetadata = stat()
        guard fstat(package, &packageMetadata) == 0 else { throw posixError() }
        guard FileVersion.regular("manifest.json", in: package) != nil else {
            throw SketchError.invalid("A package manifest is missing or is not a regular file.")
        }
        let (manifestData, manifestInfo) = try boundedReadWithStat("manifest.json", from: package, limit: manifestLimit)
        let digest = hexDigest(SHA256.hash(data: manifestData))
        let records: [PayloadRecord]
        if payloadFreeDigests.withLock({ $0.contains(digest) }) {
            records = []
        } else {
            records = try decodeManifest(manifestData).payloads
            if records.isEmpty { rememberPayloadFree(digest) }
        }
        let manifest = FileVersion(manifestInfo)
        let required = records.filter { $0.purpose == .importedBRep }
        let requiredNames = required.map { String($0.path.dropFirst("geometry/".count)) }
        // Capture metadata before hashing. The final check can detect changes without reading payloads twice.
        let payloads = payloadVersions(requiredNames, in: package)
        _ = try readRequiredGeometry(required, from: package, retainData: false)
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
            var allowed = Set(records.filter { $0.path.hasPrefix(name + "/") }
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
        let version = ReplacementVersion(package: FileVersion(packageMetadata), manifest: manifest,
                                         directories: directories, payloads: payloads)
        let captured = captureGeneration ? Generation(
            device: packageMetadata.st_dev, inode: packageMetadata.st_ino,
            manifestDigest: digest,
            seconds: manifestInfo.st_mtimespec.tv_sec, nanoseconds: manifestInfo.st_mtimespec.tv_nsec
        ) : nil
        return (version, captured)
    }

    private static func matchesReplacementVersion(_ expected: ReplacementVersion, at url: URL) -> Bool {
        guard let package = try? fileDescriptor(url, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) else { return false }
        defer { close(package) }
        guard FileVersion.regular("manifest.json", in: package) == expected.manifest,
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
        let geometry = openat(package, "geometry", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard geometry >= 0 else { return nil }
        defer { close(geometry) }
        var versions: [String: FileVersion] = [:]
        for name in names {
            guard let version = FileVersion.regular(name, in: geometry) else { return nil }
            versions[name] = version
        }
        return versions
    }

    private static func fileDescriptor(_ url: URL, flags: Int32) throws -> Int32 {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileReadInvalidFileName) }
            let descriptor = Darwin.open(path, flags | O_CLOEXEC)
            guard descriptor >= 0 else { throw posixError() }
            return descriptor
        }
    }

    private static func mapBoundedReadError<T>(name: String, _ body: () throws -> T) throws -> T {
        do { return try body() }
        catch BoundedReadError.statFailed(let code) { throw posixError(code) }
        catch BoundedReadError.notRegularOrEmpty { throw SketchError.invalid("A package entry is empty or is not a regular file.") }
        catch BoundedReadError.exceedsLimit {
            throw SketchError.invalid(name == "manifest.json" ? "Manifest exceeds 32 MiB." : "A required payload exceeds 256 MiB.")
        }
        catch BoundedReadError.sizeMismatch { throw SketchError.invalid("A required payload size does not match its manifest record.") }
        catch BoundedReadError.changedDuringRead { throw SketchError.invalid("A package entry changed while it was being read.") }
    }

    private static func boundedReadWithStat(_ name: String, from directory: Int32, limit: Int,
                                            expectedSize: Int? = nil) throws -> (data: Data, info: stat) {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw posixError() }
        return try mapBoundedReadError(name: name) {
            try readBoundedRegularFile(descriptor: descriptor, limit: limit, expectedSize: expectedSize)
        }
    }
}

/// Foundation's decoder handles the wire schema. This pass rejects duplicate decoded object keys.
struct JSONKeyScanner {
    private struct KeySlot {
        let start: Int
        let count: Int
        let hash: UInt64
    }

    let bytes: UnsafeBufferPointer<UInt8>
    private var index = 0
    private var escapeDecoder: JSONDecoder?
    private var keySlots: [KeySlot] = []

    init(bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
        keySlots.reserveCapacity(64)
    }

    static func validate(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var scanner = JSONKeyScanner(bytes: raw.bindMemory(to: UInt8.self))
            try scanner.validate()
        }
    }

    mutating func validate() throws {
        try value(depth: 0)
        whitespace()
        guard index == bytes.count else { throw invalid }
    }

    private var invalid: SketchError { .invalid("Malformed native document JSON.") }
    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }
    private mutating func whitespace() {
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 32 || byte == 9 || byte == 13 || byte == 10 { index += 1 } else { break }
        }
    }
    private mutating func consume(_ byte: UInt8) -> Bool {
        whitespace()
        guard index < bytes.count, bytes[index] == byte else { return false }
        index += 1
        return true
    }
    private mutating func string(hash: Bool = false) throws -> (range: Range<Int>, needsDecoding: Bool, digest: UInt64) {
        let start = index
        guard index < bytes.count, bytes[index] == 34 else { throw invalid }
        index += 1
        var needsDecoding = false
        var digest: UInt64 = 14695981039346656037
        let count = bytes.count
        while index < count {
            let byte = bytes[index]
            index += 1
            if byte == 34 { return (start..<index, needsDecoding, digest) }
            if byte == 92 {
                needsDecoding = true
                guard index < count else { throw invalid }
                index += 1
            } else if byte < 32 {
                throw invalid
            } else if hash && byte >= 128 {
                // Swift keys compare canonically equivalent Unicode spellings as equal.
                needsDecoding = true
            } else if hash && !needsDecoding {
                digest = (digest ^ UInt64(byte)) &* 1099511628211
            }
        }
        throw invalid
    }

    private mutating func decodeKey(_ range: Range<Int>, needsDecoding: Bool) throws -> String {
        if !needsDecoding {
            let inner = (range.lowerBound + 1)..<(range.upperBound - 1)
            return String(decoding: bytes[inner], as: UTF8.self)
        }
        let decoder = escapeDecoder ?? {
            let created = JSONDecoder()
            escapeDecoder = created
            return created
        }()
        let slice = Data(bytes: bytes.baseAddress! + range.lowerBound, count: range.count)
        return try decoder.decode(String.self, from: slice)
    }

    private mutating func value(depth: Int) throws {
        guard depth < 64 else { throw invalid }
        whitespace()
        guard index < bytes.count else { throw invalid }
        switch bytes[index] {
        case 123:
            index += 1
            if consume(125) { return }
            let base = keySlots.count
            defer {
                let extra = keySlots.count - base
                if extra > 0 { keySlots.removeLast(extra) }
            }
            var escapedKeys: Set<String>?
            repeat {
                whitespace()
                let (range, needsDecoding, digest) = try string(hash: true)
                if !needsDecoding && escapedKeys == nil && keySlots.count - base < 24 {
                    let keyStart = range.lowerBound + 1
                    let keyLen = range.count - 2
                    let ptr = bytes.baseAddress!
                    for k in base..<keySlots.count {
                        let slot = keySlots[k]
                        if slot.hash == digest && slot.count == keyLen &&
                            (keyLen == 0 || memcmp(ptr + slot.start, ptr + keyStart, keyLen) == 0) {
                            throw SketchError.invalid("Duplicate manifest field.")
                        }
                    }
                    keySlots.append(KeySlot(start: keyStart, count: keyLen, hash: digest))
                } else {
                    if escapedKeys == nil {
                        var promoted = Set<String>(minimumCapacity: (keySlots.count - base) + 8)
                        for k in base..<keySlots.count {
                            let slot = keySlots[k]
                            promoted.insert(String(decoding: bytes[slot.start..<(slot.start + slot.count)], as: UTF8.self))
                        }
                        escapedKeys = promoted
                    }
                    let key = try decodeKey(range, needsDecoding: needsDecoding)
                    guard escapedKeys!.insert(key).inserted else {
                        throw SketchError.invalid("Duplicate manifest field.")
                    }
                }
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
            while index < bytes.count {
                let byte = bytes[index]
                if byte > 32 && byte != 44 && byte != 93 && byte != 125 { index += 1 } else { break }
            }
            guard start != index else { throw invalid }
        }
    }
}
