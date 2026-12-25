import Darwin
import Foundation
import MacCadCore
import MacCadSketch

public enum RecoveryStore {
    private static let discardMarkerPrefix = "discarded-"
    private static let discardMarkerLimit = 1024 * 1024
    private static let lockName = "session.lock"

    fileprivate struct DiscardKey: Codable, Hashable, Sendable { let session: CADID; let item: UUID }
    public struct QuitDiscard: Sendable { fileprivate let entry: Entry; fileprivate let directory: URL; fileprivate let lease: Lease }

    public struct Entry: Codable, Sendable, Identifiable {
        public let id: CADID; public let documentId: CADID; public let revision: UInt64
        public let date: Date; public let source: URL?; public let generation: NativePackage.Generation?
        fileprivate let item: UUID
        public var title: String { source?.deletingPathExtension().lastPathComponent ?? "Untitled" }
        fileprivate var discardKey: DiscardKey { DiscardKey(session: id, item: item) }
    }

    public struct Offer: Sendable, Identifiable {
        public let entry: Entry; public let divergent: Bool; public var id: CADID { entry.id }
    }

    public final class Claim: Sendable {
        public let entry: Entry; fileprivate let directory: URL; private let lease: Lease
        fileprivate init(entry: Entry, directory: URL, lease: Lease) {
            self.entry = entry; self.directory = directory; self.lease = lease
        }

        public func load() async throws -> PartPackage {
            let package = try await NativePackage.open(RecoveryStore.payload(entry.item, in: directory))
            guard package.manifest.documentId == entry.documentId, package.manifest.revision == entry.revision else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return package
        }

        public func discard() throws {
            try RecoveryStore.writeDiscardMarker([quitDiscard], in: directory.deletingLastPathComponent())
        }

        public var quitDiscard: QuitDiscard { QuitDiscard(entry: entry, directory: directory, lease: lease) }
    }

    public actor Session {
        private let root: URL; private let id: CADID; private var lease: Lease?
        private let beforePublication: (@Sendable (Entry) throws -> Void)?
        private var entry: Entry?; private var entryEpoch: UInt64 = 0, epoch: UInt64 = 0, clearedThrough: UInt64 = 0

        public init(root: URL = RecoveryStore.defaultRoot, id: CADID = CADID()) {
            self.init(root: root, id: id, beforePublication: nil)
        }
        init(root: URL, id: CADID = CADID(), beforePublication: (@Sendable (Entry) throws -> Void)?) {
            self.root = root; self.id = id; self.beforePublication = beforePublication
        }

        public var currentSnapshot: Entry? { entry }

        public func snapshot(_ package: PartPackage, source: URL?, generation: NativePackage.Generation?,
                             epoch requested: UInt64) throws {
            let revision = package.manifest.revision
            guard requested >= epoch, revision > clearedThrough,
                  entry.map({ $0.revision < revision || requested > entryEpoch }) ?? true else { return }
            try Task.checkCancellation()
            let directory = root.appendingPathComponent(id.description, isDirectory: true)
            if lease == nil {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                lease = try Lease(directory)
            }
            let snapshot = Entry(id: id, documentId: package.manifest.documentId, revision: revision, date: Date(),
                                 source: source, generation: generation, item: UUID())
            let staged = payload(snapshot.item, in: directory)
            do {
                _ = try NativePackage.write(package, to: staged, expecting: .absent)
                try beforePublication?(snapshot)
                try Task.checkCancellation()
                try JSONEncoder().encode(snapshot).write(to: catalog(in: directory), options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: staged)
                throw error
            }
            let previous = entry
            entry = snapshot
            entryEpoch = requested
            epoch = requested
            if let previous { try? FileManager.default.removeItem(at: payload(previous.item, in: directory)) }
        }

        public func prepareQuitDiscard(epoch requested: UInt64) throws -> QuitDiscard? {
            try Task.checkCancellation()
            guard requested >= epoch else { throw CancellationError() }
            epoch = requested
            return entry.flatMap(discardCandidate)
        }

        @discardableResult
        public func clear(through revision: UInt64, epoch requested: UInt64, all: Bool = false,
                          claim: Claim? = nil) throws -> Entry? {
            try Task.checkCancellation()
            guard requested >= epoch else { throw CancellationError() }
            // Fence canceled writes even if the cleanup later fails. Keep the prior catalog and
            // revision watermark available until all selected entries are logically discarded.
            epoch = requested
            let current = entry.flatMap { all || $0.revision <= revision ? discardCandidate($0) : nil }
            let discards = [current, claim?.quitDiscard].compactMap { $0 }
            if !discards.isEmpty { try writeDiscardMarker(discards, in: root) }
            if current != nil { entry = nil }
            if all { clearedThrough = revision }
            else { clearedThrough = max(clearedThrough, revision) }
            return entry
        }

        private func discardCandidate(_ entry: Entry) -> QuitDiscard? {
            guard let lease else { return nil }
            return QuitDiscard(entry: entry, directory: root.appendingPathComponent(id.description, isDirectory: true),
                               lease: lease)
        }
    }

    public static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MacCad/Recovery-v1", isDirectory: true)
    }

    public static func commitQuitDiscards(_ discards: [QuitDiscard], in root: URL = defaultRoot) async throws {
        guard !discards.isEmpty else { return }
        try await Task.detached(priority: .utility) {
            try Self.writeDiscardMarker(discards, in: root)
        }.value
    }

    private static func writeDiscardMarker(_ discards: [QuitDiscard], in root: URL) throws {
        let rootPath = root.standardizedFileURL.path
        guard discards.allSatisfy({ $0.directory.deletingLastPathComponent().standardizedFileURL.path == rootPath }) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let data = try JSONEncoder().encode(Set(discards.map { $0.entry.discardKey }))
        guard data.count <= discardMarkerLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        let marker = root.appendingPathComponent(discardMarkerPrefix + UUID().uuidString + ".json")
        // Publication is the commit point. An interrupted cleanup cannot re-offer a discarded snapshot.
        try data.write(to: marker, options: .atomic)
        var cleaned = true
        for discard in discards {
            do {
                try completeDiscard(discard.entry.discardKey, in: discard.directory)
            } catch {
                cleaned = false
            }
        }
        if cleaned { try? FileManager.default.removeItem(at: marker) }
    }

    public static func offers(in root: URL = defaultRoot) async -> [Offer] {
        finishPublishedDiscards(in: root)
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var discarded: Set<DiscardKey>?
        var offers: [Offer] = []
        for directory in children {
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  let lease = try? Lease(directory, create: false) else { continue }
            let entry: Entry
            do { entry = try readEntry(directory) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                withExtendedLifetime(lease) { removeUnreferenced(in: directory, keeping: nil) }
                continue
            } catch { continue }
            guard entry.id.description == directory.lastPathComponent else { continue }
            withExtendedLifetime(lease) { removeUnreferenced(in: directory, keeping: entry.item) }
            if discarded == nil {
                guard let loaded = try? discardedKeys(in: root) else { continue }
                discarded = loaded
            }
            guard discarded?.contains(entry.discardKey) == false else { continue }
            let claim = Claim(entry: entry, directory: directory, lease: lease)
            guard (try? await claim.load()) != nil else { continue }
            let divergent: Bool
            if let source = entry.source, let expected = entry.generation {
                divergent = (try? await NativePackage.matchesRecoverySource(at: source, expected: expected)) != true
            } else { divergent = entry.source != nil }
            offers.append(Offer(entry: entry, divergent: divergent))
        }
        return offers.sorted { $0.entry.date > $1.entry.date }
    }

    public static func claim(_ offer: Offer, in root: URL = defaultRoot) throws -> Claim {
        let directory = root.appendingPathComponent(offer.id.description, isDirectory: true)
        let lease: Lease
        do { lease = try Lease(directory, create: false) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            // Cleanup removes the folder of a discarded session.
            throw CocoaError(.fileReadNoSuchFile)
        }
        let entry = try readEntry(directory)
        guard entry.id == offer.id, entry.item == offer.entry.item else { throw CocoaError(.fileReadCorruptFile) }
        guard try !discardedKeys(in: root).contains(entry.discardKey) else { throw CocoaError(.fileReadNoSuchFile) }
        return Claim(entry: entry, directory: directory, lease: lease)
    }

    private static func discardedKeys(in root: URL) throws -> Set<DiscardKey> {
        // Check after acquiring the session lock so a cleanup interrupted by app termination is visible.
        try discardMarkers(in: root).values.reduce(into: []) { $0.formUnion($1) }
    }

    private static func discardMarkers(in root: URL) throws -> [URL: Set<DiscardKey>] {
        let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var markers: [URL: Set<DiscardKey>] = [:]
        for url in children where url.pathExtension == "json" {
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix(discardMarkerPrefix),
                  UUID(uuidString: String(name.dropFirst(discardMarkerPrefix.count))) != nil else { continue }
            do {
                markers[url] = try readRecord(Set<DiscardKey>.self, at: url, limit: discardMarkerLimit)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileReadCorruptFile {
                // Cleanup may remove another session's marker, and a damaged record cannot identify discarded snapshots.
                continue
            } catch is DecodingError {
                continue
            }
        }
        return markers
    }

    private static func finishPublishedDiscards(in root: URL) {
        guard let markers = try? discardMarkers(in: root), !markers.isEmpty else { return }
        let keys = markers.values.reduce(into: Set<DiscardKey>()) { $0.formUnion($1) }
        let finished = keys.filter { key in
            let directory = root.appendingPathComponent(key.session.description, isDirectory: true)
            var info = stat()
            guard lstat(directory.path, &info) == 0 else { return errno == ENOENT }
            guard info.st_mode & S_IFMT == S_IFDIR, let lease = try? Lease(directory, create: false) else { return false }
            return withExtendedLifetime(lease) {
                do { try completeDiscard(key, in: directory); return true }
                catch { return false }
            }
        }
        for (marker, keys) in markers where keys.isSubset(of: finished) {
            try? FileManager.default.removeItem(at: marker)
        }
    }

    private static func readEntry(_ directory: URL) throws -> Entry {
        try readRecord(Entry.self, at: catalog(in: directory), limit: 65_536)
    }

    private static func readRecord<Record: Decodable>(_ type: Record.Type, at url: URL, limit: Int) throws -> Record {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let failure = errno
            if failure == ENOENT { throw CocoaError(.fileReadNoSuchFile) }
            if failure == ELOOP { throw CocoaError(.fileReadCorruptFile) }
            throw posixError(failure)
        }
        let data: Data
        do {
            data = try readBoundedRegularFile(descriptor: fd, limit: limit).data
        } catch is BoundedReadError {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode(type, from: data)
    }

    private static func completeDiscard(_ key: DiscardKey, in directory: URL) throws {
        do {
            let entry = try readEntry(directory)
            guard entry.id == key.session else { throw CocoaError(.fileReadCorruptFile) }
            if entry.item == key.item { try removeIfPresent(catalog(in: directory)) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
        try removeIfPresent(payload(key.item, in: directory))
    }

    /// Removes payloads and staging folders left by an interrupted snapshot. The caller holds the session lease.
    private static func removeUnreferenced(in directory: URL, keeping item: UUID?) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: directory.path) else { return }
        let stagingPrefix = ".maccad-", payloadSuffix = ".maccad"
        for name in names {
            let isStaging = name.hasPrefix(stagingPrefix) && UUID(uuidString: String(name.dropFirst(stagingPrefix.count))) != nil
            let payloadItem = name.hasSuffix(payloadSuffix) ? UUID(uuidString: String(name.dropLast(payloadSuffix.count))) : nil
            if isStaging || (payloadItem != nil && payloadItem != item) {
                try? files.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        if item == nil, (try? files.contentsOfDirectory(atPath: directory.path)) == [lockName] {
            try? files.removeItem(at: directory)
        }
    }

    private static func removeIfPresent(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {}
    }

    private static func catalog(in directory: URL) -> URL { directory.appendingPathComponent("entry.json") }
    private static func payload(_ item: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(item.uuidString + ".maccad", isDirectory: true)
    }

    fileprivate final class Lease: Sendable {
        private let descriptor: Int32
        init(_ directory: URL, create: Bool = true) throws {
            let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
            let path = directory.appendingPathComponent(RecoveryStore.lockName).path
            let descriptor = open(path, flags | (create ? O_CREAT : 0), 0o600)
            guard descriptor >= 0 else { throw posixError() }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                close(descriptor)
                throw posixError(code)
            }
            // Cleanup can remove an ended session between opening its lock and acquiring it.
            var held = stat(), current = stat()
            guard fstat(descriptor, &held) == 0, lstat(path, &current) == 0,
                  held.st_dev == current.st_dev, held.st_ino == current.st_ino else {
                close(descriptor)
                throw posixError(ENOENT)
            }
            self.descriptor = descriptor
        }
        deinit { close(descriptor) }
    }
}
