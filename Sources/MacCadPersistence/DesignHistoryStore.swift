import CryptoKit
import Darwin
import Foundation
import MacCadCore
import MacCadSketch

/// A snapshot is a complete native package plus a small index card. The pair
/// becomes visible in one rename. No changes to the source or recovery catalog.
public actor DesignHistoryStore {
    public struct Entry: Identifiable, Codable, Equatable, Sendable {
        public let id: CADID
        public let documentID: CADID
        public let revision: UInt64
        public let name: String
        public let date: Date
        public let parent: CADID?
        public let rationale: String?
        fileprivate let digest: String
        fileprivate let replayDigest: Data?
        public var hasReplay: Bool { replayDigest != nil }
    }

    private let root: URL
    private let files = FileManager.default

    public init(root: URL = RecoveryStore.defaultRoot.deletingLastPathComponent().appendingPathComponent("DesignHistory-v1")) {
        self.root = root
    }

    private func directory(_ documentID: CADID, create: Bool) throws -> URL? {
        let folder = root.appendingPathComponent(documentID.description, isDirectory: true)
        for url in [root, folder] {
            if !files.fileExists(atPath: url.path) {
                guard create else { return nil }
                try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            guard try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return folder
    }

    private func read(_ url: URL, documentID: CADID) throws -> Entry {
        guard try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let fd = Darwin.open(url.appendingPathComponent("entry.json").path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw posixError() }
        let data = try readBoundedRegularFile(descriptor: fd, limit: 8192).data
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        guard entry.documentID == documentID, entry.id.description == url.lastPathComponent else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return entry
    }

    public func list(_ documentID: CADID) throws -> [Entry] {
        guard let folder = try directory(documentID, create: false) else { return [] }
        let urls = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return try urls.compactMap { url -> Entry? in
            try Task.checkCancellation()
            guard UUID(uuidString: url.lastPathComponent) != nil else { return nil }
            // One unreadable card must not strand every other snapshot.
            return try? read(url, documentID: documentID)
        }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    public func capture(_ package: PartPackage, name: String, parent: CADID? = nil, rationale: String? = nil, replay: Data? = nil) throws -> Entry {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80, title.utf8.count <= 512,
              title.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw SketchError.invalid("Enter a snapshot name of 1–80 characters on one line.")
        }
        let documentID = package.manifest.documentId
        let note = rationale?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let note, note.utf8.count > 1024 || note.rangeOfCharacter(from: .controlCharacters) != nil {
            throw SketchError.invalid("Keep the design decision on one line within 1024 bytes.")
        }
        if let parent { _ = try locate(parent, in: documentID) }
        guard let folder = try directory(documentID, create: true) else { throw CocoaError(.fileNoSuchFile) }
        let id = CADID()
        let destination = folder.appendingPathComponent(id.description)
        let stage = try makeStagingDirectory(beside: destination)
        defer { try? files.removeItem(at: stage) }
        let written = try NativePackage.write(package, to: stage.appendingPathComponent("Design.maccad"), expecting: .absent)
        if let replay {
            guard parent != nil, (1...262144).contains(replay.count) else {
                throw SketchError.invalid("Save a modeling plan of at most 256 KiB with its parent snapshot.")
            }
            try replay.write(to: stage.appendingPathComponent("Steps.json"), options: .withoutOverwriting)
        }
        let entry = Entry(id: id, documentID: documentID, revision: package.manifest.revision,
                          name: title, date: Date(), parent: parent, rationale: note?.isEmpty == true ? nil : note, digest: written.manifestDigest,
                          replayDigest: replay.map { Data(SHA256.hash(data: $0)) })
        try JSONEncoder().encode(entry).write(to: stage.appendingPathComponent("entry.json"))
        try Task.checkCancellation()
        try files.moveItem(at: stage, to: destination)
        return entry
    }

    private func locate(_ id: CADID, in documentID: CADID) throws -> (URL, Entry) {
        guard let folder = try directory(documentID, create: false) else { throw CocoaError(.fileNoSuchFile) }
        let url = folder.appendingPathComponent(id.description)
        return (url, try read(url, documentID: documentID))
    }

    public func load(_ id: CADID, in documentID: CADID) async throws -> PartPackage {
        let (url, entry) = try locate(id, in: documentID)
        let loaded = try await NativePackage.load(url.appendingPathComponent("Design.maccad"))
        guard loaded.generation.manifestDigest == entry.digest,
              loaded.package.manifest.documentId == documentID,
              loaded.package.manifest.revision == entry.revision else {
            throw SketchError.invalid("The saved snapshot changed on disk. Choose another snapshot.")
        }
        return loaded.package
    }

    public func replay(_ id: CADID, in documentID: CADID) throws -> Data {
        let (url, entry) = try locate(id, in: documentID)
        guard let digest = entry.replayDigest else { throw SketchError.invalid("This snapshot has no recorded plan.") }
        let fd = Darwin.open(url.appendingPathComponent("Steps.json").path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw posixError() }
        let data = try readBoundedRegularFile(descriptor: fd, limit: 262144).data
        guard Data(SHA256.hash(data: data)) == digest else {
            throw SketchError.invalid("The saved modeling plan changed on disk.")
        }
        return data
    }

    public func remove(_ id: CADID, in documentID: CADID) throws {
        let (url, _) = try locate(id, in: documentID)
        try files.removeItem(at: url)
    }
}
