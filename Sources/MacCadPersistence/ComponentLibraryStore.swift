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
        public let componentID: CADID?
    }

    public struct Catalog: Sendable {
        public let entries: [Entry]
        public let damagedRows: [DamagedRow]
        public let isPartial: Bool
        public let diagnostic: String?
        public let resetToken: ResetToken?
    }

    public struct DamagedRow: Identifiable, Sendable {
        public let id: UUID
        public let label: String
        public let diagnostic: String
        fileprivate let storeID: UUID
        fileprivate let generation: FileVersion
        fileprivate let removalRange: Range<Int>
        fileprivate let fingerprint: Data
    }

    public struct ResetToken: Sendable {
        fileprivate let storeID: UUID
        fileprivate let generation: FileVersion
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
        let componentID: CADID?

        init(id: UUID, name: String, capturedAt: Date, manifest: Data, geometry: [String: Data], thumbnail: Data?, componentID: CADID?) {
            self.id = id; self.name = name; self.capturedAt = capturedAt
            self.manifest = manifest; self.geometry = geometry; self.thumbnail = thumbnail; self.componentID = componentID
        }

        init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: WireKey.self)
            try object.requireKeys(["id", "name", "capturedAt", "manifest", "geometry", "thumbnail", "componentID"])
            id = try object.decode(UUID.self, forKey: "id")
            name = try object.decode(String.self, forKey: "name")
            capturedAt = try object.decode(Date.self, forKey: "capturedAt")
            manifest = try object.decode(Data.self, forKey: "manifest")
            geometry = try object.decode([String: Data].self, forKey: "geometry")
            thumbnail = try object.decodeIfPresent(Data.self, forKey: "thumbnail")
            componentID = try object.decodeIfPresent(CADID.self, forKey: "componentID")
        }

        var byteCount: Int {
            name.utf8.count + manifest.count + (thumbnail?.count ?? 0) + (componentID?.description.utf8.count ?? 0)
                + geometry.values.reduce(0) { $0 + $1.count }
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
            Entry(id: record.id, name: record.name, thumbnail: record.thumbnail, capturedAt: record.capturedAt,
                  package: package, componentID: record.componentID)
        }
    }

    private struct Snapshot {
        let rows: [LoadedRow]
        let version: FileVersion?
    }

    private struct StoreFile {
        let data: Data?
        let version: FileVersion?
    }

    private struct WireRow {
        let index: Int
        let valueRange: Range<Int>
        let removalRange: Range<Int>
    }

    private struct RecoveredRow {
        let wire: WireRow
        let label: String
        let content: Content

        enum Content {
            case usable(LoadedRow)
            case damaged(String)
        }
    }

    private struct RecoveredSnapshot {
        let file: StoreFile
        let rows: [RecoveredRow]
        let isPartial: Bool
        let isUnrecoverable: Bool

        func usableRow(_ id: UUID) throws -> (LoadedRow, WireRow) {
            guard !isUnrecoverable else { throw Failure.unhealthy }
            for item in rows {
                if case .usable(let row) = item.content, row.record.id == id { return (row, item.wire) }
            }
            throw Failure.missing
        }
    }

    private enum Failure: LocalizedError {
        case capacity, name, missing, invalidPart, thumbnail, format, unhealthy, busy, conflict, destination, preview

        var errorDescription: String? {
            switch self {
            case .capacity: "The component library is limited to 50 copies and 25 MiB of part and thumbnail data."
            case .name: "Enter a component name from 1 to 128 characters."
            case .missing: "This saved component is no longer in the library."
            case .invalidPart: "A library copy must rebuild as a self-contained editable part with valid geometry and relationships."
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

    public func catalog() async throws -> Catalog {
        try await withStoreLock { directory in
            let snapshot = try Self.recoverSnapshot(in: directory)
            var entries: [Entry] = []
            var damagedRows: [DamagedRow] = []
            for row in snapshot.rows {
                switch row.content {
                case .usable(let usable): entries.append(usable.entry)
                case .damaged(let diagnostic):
                    if let generation = snapshot.file.version, let data = snapshot.file.data {
                        damagedRows.append(DamagedRow(id: UUID(), label: row.label, diagnostic: diagnostic,
                                                      storeID: storeID, generation: generation,
                                                      removalRange: row.wire.removalRange,
                                                      fingerprint: Self.fingerprint(data, range: row.wire.removalRange)))
                    }
                }
            }
            let repairNeeded = snapshot.isUnrecoverable || snapshot.isPartial || !damagedRows.isEmpty
            let reset = repairNeeded ? snapshot.file.version.map { ResetToken(storeID: storeID, generation: $0) } : nil
            let diagnostic = if snapshot.isUnrecoverable {
                "The library file cannot be read as a MacCad library. Resetting the library removes its saved copies."
            } else if snapshot.isPartial {
                "Showing the saved copies within the 50-copy and 25 MiB limits. Remove copies and reopen the library to see more."
            } else {
                nil as String?
            }
            return Catalog(entries: entries, damagedRows: damagedRows, isPartial: snapshot.isPartial,
                           diagnostic: diagnostic, resetToken: reset)
        }
    }

    @discardableResult
    public func add(name: String, package: PartPackage, thumbnail: Data? = nil, componentID: CADID? = nil) async throws -> Entry {
        let acceptedName = try Self.validName(name)
        var manifest = package.manifest
        manifest.payloads.removeAll { $0.purpose == .derivedBRep }
        let imported = Set(manifest.payloads.map(\.path))
        let declared = Set(package.manifest.payloads.map(\.path))
        guard Set(package.geometry.keys).isSubset(of: declared) else { throw Failure.invalidPart }
        let record = Record(id: UUID(), name: acceptedName, capturedAt: Date(), manifest: try Self.encoder().encode(manifest),
                            geometry: package.geometry.filter { imported.contains($0.key) }, thumbnail: thumbnail, componentID: componentID)
        try Self.checkBudget([record])
        var row = try Self.load(record)
        try await verifyNative(row.entry)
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

    public func remove(id: UUID, confirmingName: String? = nil) async throws {
        try await withStoreLock { directory in
            let snapshot = try Self.recoverSnapshot(in: directory)
            let (saved, row) = try snapshot.usableRow(id)
            if let confirmingName, confirmingName != saved.record.name { throw Failure.conflict }
            guard let data = snapshot.file.data, let version = snapshot.file.version else { throw Failure.conflict }
            try Self.removeBytes(row.removalRange, from: data, replacing: version, in: directory)
        }
    }

    public func removeDamaged(_ row: DamagedRow) async throws {
        guard row.storeID == storeID else { throw Failure.conflict }
        try await withStoreLock { directory in
            let file = try Self.readStore(in: directory)
            guard file.version == row.generation, let data = file.data,
                  (0..<data.count).contains(row.removalRange.lowerBound), row.removalRange.upperBound <= data.count,
                  Self.fingerprint(data, range: row.removalRange) == row.fingerprint else { throw Failure.conflict }
            try Self.removeBytes(row.removalRange, from: data, replacing: row.generation, in: directory)
        }
    }

    public func reset(_ token: ResetToken) async throws {
        guard token.storeID == storeID else { throw Failure.conflict }
        try await withStoreLock { directory in
            try Self.publish([], replacing: token.generation, in: directory)
        }
    }

    public func exportPart(id: UUID, to destination: URL, replacingExisting: Bool = true) async throws {
        try requireExternalDestination(destination)
        let entry = try await withStoreLock { directory in
            let (row, _) = try Self.recoverSnapshot(in: directory).usableRow(id)
            return row.entry
        }
        try await verifyNative(entry)
        _ = try await NativePackage.save(entry.package, to: destination, expecting: replacingExisting ? .unchecked : .absent)
    }

    public func exportPack(to destination: URL, replacingExisting: Bool = true) async throws {
        try requireExternalDestination(destination)
        let rows = try await withStoreLock { directory in try Self.readSnapshot(in: directory).rows }
        for row in rows {
            try await verifyNative(row.entry)
        }
        let data = try Self.encode(.init(format: .pack, entries: rows.map(\.record)))
        try await STEPDestination.write(to: destination, replacingExisting: replacingExisting) { stage in try data.write(to: stage) }
    }

    public func previewImport(from source: URL) async throws -> ImportPreview {
        let file = try Self.readPack(from: source)
        let rows = try Self.decode(file, as: .pack)
        for row in rows {
            try await verifyNative(row.entry)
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

    private func verifyNative(_ entry: Entry) async throws {
        try Task.checkCancellation()
        let evaluated = try await PartEvaluator(geometry: geometry).evaluate(entry.package)
        let bodies = evaluated.assembledBodies
        let hasEditableSketch = entry.componentID != nil && evaluated.sketches.values.contains {
            $0.solution.status.accepted && !$0.solution.sketch.entities.isEmpty
        }
        guard !bodies.isEmpty || hasEditableSketch, bodies.count == evaluated.active.count,
              bodies.allSatisfy({ $0.scene.properties.solidCount == 1 }),
              evaluated.states.values.allSatisfy({ $0.message == nil }),
              evaluated.assembly.diagnostics.isEmpty, evaluated.assembly.fittedDiagnostics.isEmpty,
              evaluated.assembly.screwDriveDiagnostics.isEmpty else { throw Failure.invalidPart }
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
        let bodyIDs = Set(manifest.bodies.map(\.id))
        let versions = Set(manifest.features.flatMap { feature in feature.outputs.map { BodyVersion($0.bodyId, feature.id) } })
        if let componentID = record.componentID {
            guard manifest.components.contains(where: { $0.id == componentID }),
                  NativePartInsertion.reusableComponents(in: manifest).map(\.id) == [componentID] else { throw Failure.invalidPart }
        } else if bodyIDs.isEmpty {
            throw Failure.invalidPart
        }
        // Native documents can retain missing references for repair. A portable library entry must close over them.
        guard manifest.features.allSatisfy({ feature in feature.inputs.allSatisfy { input in
                  (input.producer.map(featureIDs.contains) ?? true) && Self.hasLocalVersion(input, versions: versions)
              } }),
              manifest.assemblyJoints.allSatisfy({ bodyIDs.contains($0.parent.bodyID) && bodyIDs.contains($0.child.bodyID) }),
              manifest.screwDrives.allSatisfy({ drive in
                  versions.contains(BodyVersion(drive.shaft.bodyID, drive.shaft.featureID))
                      && versions.contains(BodyVersion(drive.nut.bodyID, drive.nut.featureID))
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

    private static func hasLocalVersion(_ input: FeatureInput, versions: Set<BodyVersion>) -> Bool {
        switch input {
        case .target(let version), .tool(let version), .face(let version, _), .edge(let version, _),
             .vertex(let version, _), .projectedEdge(let version, _, _):
            versions.contains(version)
        case .datum, .profile, .featureSource, .pathNormal:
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
        // On macOS two first writers racing openat(O_CREAT | O_NOFOLLOW)
        // can leave the losing writer with ENOENT. Elect one creator, then
        // open the winner's existing file without another creation attempt.
        let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var lock = openat(directory, Self.lockFilename, flags | O_CREAT | O_EXCL, 0o600)
        if lock < 0 && (errno == EEXIST || errno == ENOENT) {
            lock = openat(directory, Self.lockFilename, flags)
        }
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

    private static func readStore(in directory: Int32) throws -> StoreFile {
        let descriptor = openat(directory, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT { return StoreFile(data: nil, version: nil) }
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else { throw posixError() }
        guard metadata.st_mode & S_IFMT == S_IFREG else { throw Failure.unhealthy }
        let before = FileVersion(metadata)
        let data: Data?
        if metadata.st_size > 0, metadata.st_size <= maximumWireBytes {
            let count = Int(metadata.st_size)
            guard let bytes = try handle.read(upToCount: count + 1), bytes.count == count else { throw Failure.conflict }
            data = bytes
        } else {
            data = nil
        }
        guard try version(filename, in: directory) == before else { throw Failure.conflict }
        return StoreFile(data: data, version: before)
    }

    private static func readSnapshot(in directory: Int32) throws -> Snapshot {
        let file = try readStore(in: directory)
        guard let data = file.data else {
            if file.version != nil { throw Failure.unhealthy }
            return Snapshot(rows: [], version: nil)
        }
        do {
            let rows = try decode(data, as: .store)
            return Snapshot(rows: rows, version: file.version)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.unhealthy
        }
    }

    private static func recoverSnapshot(in directory: Int32) throws -> RecoveredSnapshot {
        let file = try readStore(in: directory)
        guard let data = file.data else {
            return RecoveredSnapshot(file: file, rows: [], isPartial: false, isUnrecoverable: file.version != nil)
        }
        let framing: RowFraming.Result
        do {
            framing = try RowFraming.scan(data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return RecoveredSnapshot(file: file, rows: [], isPartial: false, isUnrecoverable: true)
        }

        var rows: [RecoveredRow] = []
        var isPartial = framing.isPartial
        var remaining = maximumPayloadBytes
        var positions: [UUID: Int] = [:]
        var duplicates: Set<UUID> = []
        var hasDamage = false
        let decoder = JSONDecoder()
        for wire in framing.rows {
            try Task.checkCancellation()
            let fallbackLabel = "Saved copy \(wire.index + 1)"
            var label = fallbackLabel
            do {
                let bytes = data[wire.valueRange]
                try JSONKeyScanner.validate(bytes)
                let record = try decoder.decode(Record.self, from: bytes)
                if let name = try? validName(record.name), name == record.name { label = name }
                guard record.byteCount <= maximumPayloadBytes else { throw Failure.capacity }
                guard record.byteCount <= remaining else { isPartial = true; break }
                remaining -= record.byteCount
                let usable = try load(record)
                if positions.updateValue(wire.index, forKey: record.id) != nil { duplicates.insert(record.id) }
                rows.append(RecoveredRow(wire: wire, label: label, content: .usable(usable)))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                hasDamage = true
                let diagnostic = switch error {
                case Failure.capacity: "This saved copy exceeds the library’s size limit."
                case Failure.thumbnail: "This saved copy has a damaged thumbnail."
                case Failure.invalidPart: "This saved copy has invalid part or geometry data."
                default: "This saved copy has unreadable library data."
                }
                rows.append(RecoveredRow(wire: wire, label: label, content: .damaged(diagnostic)))
            }
        }

        // A malformed or undisplayed row can still claim an ID. Match those claims against the bounded
        // visible set before letting an identity-based action select any recovered copy.
        if (hasDamage || isPartial), !positions.isEmpty {
            _ = try RowFraming.scan(data) { index, id in
                if let known = positions[id], known != index { duplicates.insert(id) }
            }
        }
        if !duplicates.isEmpty {
            rows = rows.map { row in
                guard case .usable(let usable) = row.content, duplicates.contains(usable.record.id) else { return row }
                return RecoveredRow(wire: row.wire, label: row.label,
                                    content: .damaged("This saved copy shares an identifier with another copy."))
            }
        }
        return RecoveredSnapshot(file: file, rows: rows, isPartial: isPartial, isUnrecoverable: false)
    }

    private static func fingerprint(_ data: Data, range: Range<Int>) -> Data {
        Data(SHA256.hash(data: data[range]))
    }

    private static func removeBytes(_ range: Range<Int>, from data: Data, replacing version: FileVersion,
                                    in directory: Int32) throws {
        var survivors = Data(capacity: data.count - range.count)
        survivors.append(data[..<range.lowerBound])
        survivors.append(data[range.upperBound...])
        try publish(survivors, replacing: version, in: directory)
    }

    private static func publish(_ records: [Record], replacing expected: FileVersion?, in directory: Int32) throws {
        try checkBudget(records)
        try publish(encode(.init(format: .store, entries: records)), replacing: expected, in: directory)
    }

    private static func publish(_ data: Data, replacing expected: FileVersion?, in directory: Int32) throws {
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

extension ComponentLibraryStore {
    /// Indexes array element boundaries without decoding their payloads. Only the saved v1 envelope
    /// uses this path. The portable pack always passes the complete strict decoder.
    private struct RowFraming {
        struct Result {
            var rows: [WireRow] = []
            var isPartial = false
        }

        private let bytes: UnsafeBufferPointer<UInt8>
        private var offset = 0
        private var cancellationOffset = 0

        static func scan(_ data: Data, visitID: ((Int, UUID) -> Void)? = nil) throws -> Result {
            try data.withUnsafeBytes { raw in
                var scanner = RowFraming(bytes: raw.bindMemory(to: UInt8.self))
                return try scanner.store(visitID: visitID)
            }
        }

        private var current: UInt8? { offset < bytes.count ? bytes[offset] : nil }

        private mutating func store(visitID: ((Int, UUID) -> Void)?) throws -> Result {
            try expect(UInt8(ascii: "{"))
            var fields: Set<String> = []
            var result = Result()
            repeat {
                let range = try stringRange()
                guard let key = try string(in: range, upToBytes: 44), fields.insert(key).inserted else { throw Failure.format }
                try expect(UInt8(ascii: ":"))
                switch key {
                case "format":
                    let range = try stringRange()
                    guard try string(in: range, upToBytes: 180) == Format.store.rawValue else { throw Failure.format }
                case "version":
                    try space()
                    let start = offset
                    try scalar()
                    guard offset - start <= 32, try JSONDecoder().decode(Int.self, from: Data(bytes[start..<offset])) == 1 else {
                        throw Failure.format
                    }
                case "entries":
                    result = try entries(visitID: visitID)
                default: throw Failure.format
                }
            } while try take(UInt8(ascii: ","))
            try expect(UInt8(ascii: "}"))
            try space()
            guard fields == ["format", "version", "entries"], offset == bytes.count else { throw Failure.format }
            return result
        }

        private mutating func entries(visitID: ((Int, UUID) -> Void)?) throws -> Result {
            try expect(UInt8(ascii: "["))
            var result = Result()
            if try take(UInt8(ascii: "]")) { return result }
            var index = 0
            var precedingComma: Int?
            while true {
                let start = offset
                if let visitID, current == UInt8(ascii: "{") {
                    try object(depth: 1) { visitID(index, $0) }
                } else {
                    try value(depth: 1)
                }
                let end = offset
                try space()
                let separator = offset
                let last = try take(UInt8(ascii: "]"))
                if !last { try expect(UInt8(ascii: ",")) }
                if index < maximumEntries {
                    let removalStart = precedingComma ?? start
                    let removalEnd = precedingComma == nil && !last ? separator + 1 : end
                    result.rows.append(WireRow(index: index, valueRange: start..<end, removalRange: removalStart..<removalEnd))
                } else {
                    result.isPartial = true
                }
                if last { return result }
                precedingComma = separator
                index += 1
                try space()
            }
        }

        private mutating func value(depth: Int) throws {
            guard depth < 128 else { throw Failure.format }
            try space()
            switch current {
            case UInt8(ascii: "{"):
                try object(depth: depth)
            case UInt8(ascii: "["):
                offset += 1
                if try take(UInt8(ascii: "]")) { return }
                repeat { try value(depth: depth + 1) } while try take(UInt8(ascii: ","))
                try expect(UInt8(ascii: "]"))
            case UInt8(ascii: "\""):
                _ = try stringRange()
            default:
                try scalar()
            }
        }

        private mutating func object(depth: Int, visitID: ((UUID) -> Void)? = nil) throws {
            try expect(UInt8(ascii: "{"))
            if try take(UInt8(ascii: "}")) { return }
            repeat {
                let key = try stringRange()
                try expect(UInt8(ascii: ":"))
                try space()
                if let visitID, current == UInt8(ascii: "\""), (try? string(in: key, upToBytes: 14)) == "id" {
                    let range = try stringRange()
                    if let text = try? string(in: range, upToBytes: 218), let id = UUID(uuidString: text) {
                        visitID(id)
                    }
                } else {
                    try value(depth: depth + 1)
                }
            } while try take(UInt8(ascii: ","))
            try expect(UInt8(ascii: "}"))
        }

        private mutating func stringRange() throws -> Range<Int> {
            try space()
            let start = offset
            guard current == UInt8(ascii: "\"") else { throw Failure.format }
            offset += 1
            while let byte = current {
                try checkCancellation()
                offset += 1
                if byte == UInt8(ascii: "\"") { return start..<offset }
                if byte == UInt8(ascii: "\\") {
                    guard current != nil else { throw Failure.format }
                    offset += 1
                } else if byte < 0x20 {
                    throw Failure.format
                }
            }
            throw Failure.format
        }

        private func string(in range: Range<Int>, upToBytes limit: Int) throws -> String? {
            guard range.count <= limit else { return nil }
            let inner = (range.lowerBound + 1)..<(range.upperBound - 1)
            if !bytes[inner].contains(UInt8(ascii: "\\")) { return String(bytes: bytes[inner], encoding: .utf8) }
            return try JSONDecoder().decode(String.self, from: Data(bytes[range]))
        }

        private mutating func scalar() throws {
            try space()
            let start = offset
            // The row decoder validates the token. Framing only needs to locate its unambiguous end.
            while let byte = current, byte > 0x20,
                  byte != UInt8(ascii: ","), byte != UInt8(ascii: "]"), byte != UInt8(ascii: "}") {
                guard byte != UInt8(ascii: "{"), byte != UInt8(ascii: "["), byte != UInt8(ascii: "\""),
                      byte != UInt8(ascii: ":") else { throw Failure.format }
                try checkCancellation()
                offset += 1
            }
            guard offset > start else { throw Failure.format }
        }

        private mutating func space() throws {
            try checkCancellation()
            while let byte = current, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                try checkCancellation()
                offset += 1
            }
        }

        private mutating func take(_ byte: UInt8) throws -> Bool {
            try space()
            guard current == byte else { return false }
            offset += 1
            return true
        }

        private mutating func expect(_ byte: UInt8) throws {
            guard try take(byte) else { throw Failure.format }
        }

        private mutating func checkCancellation() throws {
            if offset >= cancellationOffset {
                try Task.checkCancellation()
                cancellationOffset = offset + 16_384
            }
        }
    }
}
