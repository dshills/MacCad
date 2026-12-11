import CryptoKit
import Darwin
import Foundation
import ImageIO
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers

/// Local, independently editable component copies, stored separately from native documents and recovery snapshots.
public actor ComponentLibraryStore {
    public static let maximumEntries = 50
    public static let maximumPayloadBytes = 25 * 1024 * 1024
    public static let maximumThumbnailBytes = 256 * 1024
    public static let maximumThumbnailDimension = 256

    private static let maximumManifestBytes = 5 * 1024 * 1024
    private static let maximumWireBytes = 2 * maximumPayloadBytes + 64 * 1024
    private static let filename = "library.json"
    private static let lockFilename = "library.lock"

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacCad/ComponentLibrary-v1", isDirectory: true)
    }

    public struct Entry: Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let thumbnail: Data?
        public let capturedAt: Date
        public let package: PartPackage
    }

    public struct ImportPreview: Sendable {
        public let names: [String]
        public let duplicateNames: Int
        fileprivate let storeID: UUID
        fileprivate let rows: [LoadedRow]
    }

    private enum Format: String, Codable {
        case store = "maccad-component-library-store"
        case pack = "maccad-component-library"
    }

    fileprivate struct Record: Codable, Sendable {
        var id: UUID
        var name: String
        let capturedAt: Date
        let manifest: Data
        let geometry: [String: Data]
        let thumbnail: Data?

        init(id: UUID, name: String, capturedAt: Date, manifest: Data, geometry: [String: Data], thumbnail: Data?) {
            self.id = id; self.name = name; self.capturedAt = capturedAt
            self.manifest = manifest; self.geometry = geometry; self.thumbnail = thumbnail
        }

        init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: WireKey.self)
            try object.requireKeys(["id", "name", "capturedAt", "manifest", "geometry", "thumbnail"])
            id = try object.decode(UUID.self, forKey: "id")
            name = try object.decode(String.self, forKey: "name")
            capturedAt = try object.decode(Date.self, forKey: "capturedAt")
            manifest = try object.decode(Data.self, forKey: "manifest")
            geometry = try object.decode([String: Data].self, forKey: "geometry")
            thumbnail = try object.decodeIfPresent(Data.self, forKey: "thumbnail")
        }

        var byteCount: Int {
            name.utf8.count + manifest.count + (thumbnail?.count ?? 0) + geometry.values.reduce(0) { $0 + $1.count }
        }
    }

    private struct Envelope: Codable {
        let format: Format
        let version: Int
        let entries: [Record]

        init(format: Format, entries: [Record]) {
            self.format = format; version = 1; self.entries = entries
        }

        init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: WireKey.self)
            try object.requireKeys(["format", "version", "entries"])
            format = try object.decode(Format.self, forKey: "format")
            version = try object.decode(Int.self, forKey: "version")
            var items = try object.nestedUnkeyedContainer(forKey: "entries")
            var records: [Record] = []
            while !items.isAtEnd {
                guard records.count < maximumEntries else { throw Failure.capacity }
                records.append(try items.decode(Record.self))
            }
            entries = records
        }
    }

    fileprivate struct LoadedRow: Sendable {
        var record: Record
        let package: PartPackage

        var entry: Entry {
            Entry(id: record.id, name: record.name, thumbnail: record.thumbnail, capturedAt: record.capturedAt, package: package)
        }
    }

    private struct Snapshot {
        let rows: [LoadedRow]
        let version: FileVersion?
    }

    private enum Failure: LocalizedError {
        case capacity, name, missing, invalidPart, thumbnail, format, unhealthy, busy, conflict, destination, preview

        var errorDescription: String? {
            switch self {
            case .capacity: "The component library is limited to 50 copies and 25 MiB of part and thumbnail data."
            case .name: "Enter a component name from 1 to 128 characters."
            case .missing: "This saved component is no longer in the library."
            case .invalidPart: "A library copy must rebuild as one self-contained editable solid with valid geometry."
            case .thumbnail: "A library thumbnail must be a complete PNG up to 256 × 256 pixels and 256 KiB."
            case .format: "This file is not a valid version 1 MacCad component library pack."
            case .unhealthy: "The component library could not be read completely. Its existing contents were left in place."
            case .busy: "The component library is in use by another process. Try again."
            case .conflict: "The component library changed before the update could be saved."
            case .destination: "Choose an export destination outside the component library folder."
            case .preview: "Preview the library pack in this library before importing it."
            }
        }
    }

    private let root: URL
    private let geometry: GeometryService
    private let storeID = UUID()

    public init(root: URL? = nil, geometry: GeometryService? = nil) {
        self.root = root ?? Self.defaultRoot
        self.geometry = geometry ?? GeometryService(
            resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT", isDirectory: true))
    }

    public func list() async throws -> [Entry] {
        try await withStoreLock { directory in try Self.readSnapshot(in: directory).rows.map(\.entry) }
    }

    @discardableResult
    public func add(name: String, package: PartPackage, thumbnail: Data? = nil) async throws -> Entry {
        let acceptedName = try Self.validName(name)
        var manifest = package.manifest
        manifest.payloads.removeAll { $0.purpose == .derivedBRep }
        let imported = Set(manifest.payloads.map(\.path))
        let declared = Set(package.manifest.payloads.map(\.path))
        guard Set(package.geometry.keys).isSubset(of: declared) else { throw Failure.invalidPart }
        let record = Record(id: UUID(), name: acceptedName, capturedAt: Date(), manifest: try Self.encoder().encode(manifest),
                            geometry: package.geometry.filter { imported.contains($0.key) }, thumbnail: thumbnail)
        try Self.checkBudget([record])
        var row = try Self.load(record)
        try await verifyNative(row.package)
        return try await withStoreLock { directory in
            let before = try Self.readSnapshot(in: directory)
            let existing = before.rows.map(\.record)
            var occupied = Set(existing.map(\.id))
            row.record.id = Self.freshID(reserving: &occupied)
            try Self.publish(existing + [row.record], replacing: before.version, in: directory)
            return row.entry
        }
    }

    public func rename(id: UUID, name: String) async throws {
        let acceptedName = try Self.validName(name)
        try await withStoreLock { directory in
            let before = try Self.readSnapshot(in: directory)
            var records = before.rows.map(\.record)
            guard let index = records.firstIndex(where: { $0.id == id }) else { throw Failure.missing }
            guard records[index].name != acceptedName else { return }
            records[index].name = acceptedName
            try Self.publish(records, replacing: before.version, in: directory)
        }
    }

    public func remove(id: UUID) async throws {
        try await withStoreLock { directory in
            let before = try Self.readSnapshot(in: directory)
            let survivors = before.rows.map(\.record).filter { $0.id != id }
            guard survivors.count != before.rows.count else { throw Failure.missing }
            try Self.publish(survivors, replacing: before.version, in: directory)
        }
    }

    public func exportPart(id: UUID, to destination: URL) async throws {
        try requireExternalDestination(destination)
        let entry = try await withStoreLock { directory in
            guard let row = try Self.readSnapshot(in: directory).rows.first(where: { $0.record.id == id }) else {
                throw Failure.missing
            }
            return row.entry
        }
        try await verifyNative(entry.package)
        _ = try await NativePackage.save(entry.package, to: destination)
    }

    public func exportPack(to destination: URL) async throws {
        try requireExternalDestination(destination)
        let rows = try await withStoreLock { directory in try Self.readSnapshot(in: directory).rows }
        for row in rows {
            try await verifyNative(row.package)
        }
        let data = try Self.encode(.init(format: .pack, entries: rows.map(\.record)))
        try await STEPDestination.write(to: destination) { stage in try data.write(to: stage) }
    }

    public func previewImport(from source: URL) async throws -> ImportPreview {
        let file = try Self.readPack(from: source)
        let rows = try Self.decode(file, as: .pack)
        for row in rows {
            try await verifyNative(row.package)
        }
        return try await withStoreLock { directory in
            let existing = try Self.readSnapshot(in: directory).rows.map(\.record)
            try Self.checkBudget(existing + rows.map(\.record))
            var names = Set(existing.map { Self.nameKey($0.name) })
            let requested = rows.map { $0.record.name }
            let duplicateCount = requested.reduce(into: 0) { count, name in
                if !names.insert(Self.nameKey(name)).inserted { count += 1 }
            }
            return ImportPreview(names: requested, duplicateNames: duplicateCount, storeID: storeID, rows: rows)
        }
    }

    @discardableResult
    public func applyImport(_ preview: ImportPreview) async throws -> [Entry] {
        guard preview.storeID == storeID else { throw Failure.preview }
        return try await withStoreLock { directory in
            let before = try Self.readSnapshot(in: directory)
            let existing = before.rows.map(\.record)
            guard !preview.rows.isEmpty else { return [] }
            var occupied = Set(existing.map(\.id))
            let imported = preview.rows.map { row in
                var copy = row
                copy.record.id = Self.freshID(reserving: &occupied)
                return copy
            }
            try Self.publish(existing + imported.map(\.record), replacing: before.version, in: directory)
            return imported.map(\.entry)
        }
    }

    private func verifyNative(_ package: PartPackage) async throws {
        try Task.checkCancellation()
        let evaluated = try await PartEvaluator(geometry: geometry).evaluate(package)
        guard let body = evaluated.assembledBodies.first, evaluated.assembledBodies.count == 1,
              body.scene.properties.solidCount == 1,
              evaluated.states.values.allSatisfy({ $0.message == nil }) else { throw Failure.invalidPart }
        try Task.checkCancellation()
    }

    private static func load(_ record: Record) throws -> LoadedRow {
        try Task.checkCancellation()
        guard record.name == (try validName(record.name)), (Date.distantPast...Date.distantFuture).contains(record.capturedAt),
              !record.manifest.isEmpty, record.manifest.count <= maximumManifestBytes else { throw Failure.invalidPart }
        try validateThumbnail(record.thumbnail)
        try JSONKeyScanner.validate(record.manifest)
        let manifest = try JSONDecoder().decode(PartManifest.self, from: record.manifest)
        let featureIDs = Set(manifest.features.map(\.id))
        guard manifest.bodies.count == 1, let body = manifest.bodies.first?.id, !manifest.features.isEmpty,
              manifest.assemblyJoints.isEmpty, manifest.screwDrives.isEmpty,
              manifest.features.allSatisfy({ feature in
                  feature.outputs.allSatisfy { $0.bodyId == body }
                    && feature.inputs.allSatisfy { input in
                        (input.producer.map(featureIDs.contains) ?? true) && Self.referencesOnly(input, body: body)
                    }
              }),
              manifest.payloads.allSatisfy({ $0.purpose == .importedBRep }),
              Set(manifest.payloads.map(\.path)) == Set(record.geometry.keys) else { throw Failure.invalidPart }
        for payload in manifest.payloads {
            try Task.checkCancellation()
            guard let data = record.geometry[payload.path], data.count == payload.lengthBytes,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == payload.sha256 else {
                throw Failure.invalidPart
            }
        }
        return LoadedRow(record: record, package: PartPackage(manifest: manifest, geometry: record.geometry))
    }

    private static func referencesOnly(_ input: FeatureInput, body: CADID) -> Bool {
        switch input {
        case .target(let version), .tool(let version), .face(let version, _), .edge(let version, _),
             .vertex(let version, _), .projectedEdge(let version, _, _):
            version.bodyId == body
        case .datum, .profile, .pathNormal:
            true
        }
    }

    private static func validateThumbnail(_ thumbnail: Data?) throws {
        guard let thumbnail else { return }
        // Reject oversized or incomplete framing before letting ImageIO decode it.
        let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        let header: [UInt8] = [0, 0, 0, 13, 73, 72, 68, 82]
        let end: [UInt8] = [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]
        guard thumbnail.count >= 33 + end.count, thumbnail.count <= maximumThumbnailBytes,
              thumbnail.starts(with: signature), thumbnail.suffix(end.count).elementsEqual(end),
              thumbnail.dropFirst(signature.count).starts(with: header) else { throw Failure.thumbnail }
        let dimensions = [UInt8](thumbnail.dropFirst(signature.count + header.count).prefix(8))
        let size = [0, 4].map { index in
            dimensions[index..<(index + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        guard size.allSatisfy({ (1...UInt32(maximumThumbnailDimension)).contains($0) }),
              let source = CGImageSourceCreateWithData(thumbnail as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              width == Int(size[0]), height == Int(size[1]),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              image.width == width, image.height == height else { throw Failure.thumbnail }
    }

    private static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.unicodeScalars.count),
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { throw Failure.name }
        return trimmed
    }

    private static func nameKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func freshID(reserving occupied: inout Set<UUID>) -> UUID {
        var id = UUID()
        while !occupied.insert(id).inserted { id = UUID() }
        return id
    }

    private static func checkBudget(_ records: [Record]) throws {
        guard records.count <= maximumEntries else { throw Failure.capacity }
        var remaining = maximumPayloadBytes
        for record in records {
            guard record.byteCount <= remaining else { throw Failure.capacity }
            remaining -= record.byteCount
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func encode(_ envelope: Envelope) throws -> Data {
        let data = try encoder().encode(envelope)
        guard data.count <= maximumWireBytes else { throw Failure.capacity }
        return data
    }

    private static func decode(_ data: Data, as format: Format) throws -> [LoadedRow] {
        try Task.checkCancellation()
        try JSONKeyScanner.validate(data)
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == 1, envelope.format == format,
              Set(envelope.entries.map(\.id)).count == envelope.entries.count else { throw Failure.format }
        try checkBudget(envelope.entries)
        return try envelope.entries.map(load)
    }

    private static func readPack(from source: URL) throws -> Data {
        guard source.isFileURL else { throw Failure.format }
        return try coordinate(source, writing: false) { url in
            try Task.checkCancellation()
            let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw posixError() }
            return try readBoundedRegularFile(descriptor: descriptor, limit: maximumWireBytes).data
        }
    }

    private func requireExternalDestination(_ url: URL) throws {
        let library = root.standardizedFileURL.resolvingSymlinksInPath().path
        let candidate = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard url.isFileURL, candidate != library, !candidate.hasPrefix(library + "/") else { throw Failure.destination }
    }

    private func withStoreLock<T>(_ work: (Int32) throws -> T) async throws -> T {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let directory = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw posixError() }
        defer { close(directory) }
        let lock = openat(directory, Self.lockFilename, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw posixError() }
        defer { close(lock) }
        var metadata = stat()
        guard fstat(lock, &metadata) == 0 else { throw posixError() }
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1 else { throw Failure.unhealthy }

        let clock = ContinuousClock(), deadline = clock.now + .seconds(5)
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { try Task.checkCancellation(); continue }
            guard errno == EWOULDBLOCK else { throw posixError() }
            guard clock.now < deadline else { throw Failure.busy }
            try await clock.sleep(for: .milliseconds(25))
        }
        defer { _ = flock(lock, LOCK_UN) }
        guard try Self.version(Self.lockFilename, in: directory) == FileVersion(metadata) else { throw Failure.conflict }
        try Task.checkCancellation()
        // No actor suspension between reading an existing snapshot and publishing its replacement.
        return try work(directory)
    }

    private static func version(_ file: String, in directory: Int32) throws -> FileVersion? {
        var info = stat()
        guard fstatat(directory, file, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.unhealthy }
        return FileVersion(info)
    }

    private static func readSnapshot(in directory: Int32) throws -> Snapshot {
        let descriptor = openat(directory, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT { return Snapshot(rows: [], version: nil) }
        guard descriptor >= 0 else { throw posixError() }
        do {
            let (data, metadata) = try readBoundedRegularFile(descriptor: descriptor, limit: maximumWireBytes)
            let before = FileVersion(metadata)
            let rows = try decode(data, as: .store)
            guard try version(filename, in: directory) == before else { throw Failure.conflict }
            return Snapshot(rows: rows, version: before)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.unhealthy
        }
    }

    private static func publish(_ records: [Record], replacing expected: FileVersion?, in directory: Int32) throws {
        try checkBudget(records)
        let data = try encode(.init(format: .store, entries: records))
        try Task.checkCancellation()
        let temporary = ".library-\(UUID().uuidString).tmp"
        let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        defer { _ = unlinkat(directory, temporary, 0) }
        let staged = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? staged.close() }
        try staged.write(contentsOf: data)
        try staged.synchronize()
        guard try version(filename, in: directory) == expected else { throw Failure.conflict }
        try Task.checkCancellation()
        let renamed = expected == nil
            ? renameatx_np(directory, temporary, directory, filename, UInt32(RENAME_EXCL))
            : renameat(directory, temporary, directory, filename)
        guard renamed == 0 else { throw posixError() }
        _ = fsync(directory)
    }
}
