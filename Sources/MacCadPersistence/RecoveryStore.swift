import Darwin
import Foundation
import MacCadCore
import MacCadSketch

public enum RecoveryStore {
    public struct Entry: Codable, Sendable, Identifiable {
        public let id: CADID
        public let documentId: CADID
        public let revision: UInt64
        public let date: Date
        public let source: URL?
        public let generation: NativePackage.Generation?
        fileprivate let item: UUID

        public var title: String { source?.deletingPathExtension().lastPathComponent ?? "Untitled" }
    }

    public struct Offer: Sendable, Identifiable {
        public let entry: Entry
        public let divergent: Bool
        public var id: CADID { entry.id }
    }

    public final class Claim: Sendable {
        public let entry: Entry
        fileprivate let directory: URL
        private let lease: Lease

        fileprivate init(entry: Entry, directory: URL, lease: Lease) {
            self.entry = entry
            self.directory = directory
            self.lease = lease
        }

        public func load() async throws -> PartPackage {
            let package = try await NativePackage.open(RecoveryStore.payload(entry.item, in: directory))
            guard package.manifest.documentId == entry.documentId, package.manifest.revision == entry.revision else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return package
        }

        public func discard() throws { try RecoveryStore.removeEntry(entry, in: directory) }
    }

    public actor Session {
        private let root: URL
        private let id: CADID
        private var lease: Lease?
        private let beforePublication: (@Sendable (Entry) throws -> Void)?
        private var entry: Entry?
        private var entryEpoch: UInt64 = 0
        private var epoch: UInt64 = 0
        private var clearedThrough: UInt64 = 0

        public init(root: URL = RecoveryStore.defaultRoot, id: CADID = CADID()) {
            self.init(root: root, id: id, beforePublication: nil)
        }

        init(root: URL, id: CADID = CADID(), beforePublication: (@Sendable (Entry) throws -> Void)?) {
            self.root = root
            self.id = id
            self.beforePublication = beforePublication
        }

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

        public func clear(through revision: UInt64, epoch requested: UInt64, all: Bool = false) throws {
            guard requested >= epoch else { return }
            epoch = requested
            if all { clearedThrough = revision }
            else { clearedThrough = max(clearedThrough, revision) }
            guard let entry, all || entry.revision <= revision else { return }
            try removeEntry(entry, in: root.appendingPathComponent(id.description, isDirectory: true))
            self.entry = nil
        }
    }

    public static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MacCad/Recovery-v1", isDirectory: true)
    }

    public static func offers(in root: URL = defaultRoot) async -> [Offer] {
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var offers: [Offer] = []
        for directory in children {
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  let lease = try? Lease(directory, create: false),
                  let entry = try? readEntry(directory), entry.id.description == directory.lastPathComponent else { continue }
            let claim = Claim(entry: entry, directory: directory, lease: lease)
            guard (try? await claim.load()) != nil else { continue }
            let divergent: Bool
            if let source = entry.source, let expected = entry.generation {
                divergent = (try? await NativePackage.observedGeneration(at: source)) != expected
            } else { divergent = entry.source != nil }
            offers.append(Offer(entry: entry, divergent: divergent))
        }
        return offers.sorted { $0.entry.date > $1.entry.date }
    }

    public static func claim(_ offer: Offer, in root: URL = defaultRoot) throws -> Claim {
        let directory = root.appendingPathComponent(offer.id.description, isDirectory: true)
        let lease = try Lease(directory, create: false)
        let entry = try readEntry(directory)
        guard entry.id == offer.id, entry.item == offer.entry.item else { throw CocoaError(.fileReadCorruptFile) }
        return Claim(entry: entry, directory: directory, lease: lease)
    }

    private static func readEntry(_ directory: URL) throws -> Entry {
        let fd = open(catalog(in: directory).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, (1...65_536).contains(info.st_size),
              let data = try file.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode(Entry.self, from: data)
    }

    private static func removeEntry(_ entry: Entry, in directory: URL) throws {
        let index = catalog(in: directory)
        do { try FileManager.default.removeItem(at: index) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {}
        try? FileManager.default.removeItem(at: payload(entry.item, in: directory))
    }

    private static func catalog(in directory: URL) -> URL { directory.appendingPathComponent("entry.json") }
    private static func payload(_ item: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(item.uuidString + ".maccad", isDirectory: true)
    }

    fileprivate final class Lease: Sendable {
        private let descriptor: Int32
        init(_ directory: URL, create: Bool = true) throws {
            let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
            let descriptor = open(directory.appendingPathComponent("session.lock").path, flags | (create ? O_CREAT : 0), 0o600)
            guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                close(descriptor)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            self.descriptor = descriptor
        }
        deinit { close(descriptor) }
    }
}
