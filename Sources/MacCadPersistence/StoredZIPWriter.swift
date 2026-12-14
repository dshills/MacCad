import Darwin
import Foundation

/// Writes regular files to an uncompressed ZIP archive in a private staging directory.
final class StoredZIPWriter {
    enum Failure: LocalizedError {
        case invalidPath, conflictingPath, archiveLimit, closed, sizeMismatch

        var errorDescription: String? {
            switch self {
            case .invalidPath: "An archive entry needs a safe relative file path."
            case .conflictingPath: "Two archive entries share a file path or conflict with a folder."
            case .archiveLimit: "The ZIP archive exceeds its size or ZIP32 entry limit."
            case .closed: "The ZIP archive is already closed."
            case .sizeMismatch: "The written ZIP archive size did not match the expected size."
            }
        }
    }

    private struct Entry {
        let name: Data
        let checksum: UInt32
        let size: UInt32
        let offset: UInt32
    }

    private struct PathNode {
        var children: [String: Int] = [:]
        var isFile = false
    }

    private static let localHeaderSize: UInt64 = 30
    private static let directoryHeaderSize: UInt64 = 46
    private static let endSize: UInt64 = 22
    // All-ones sizes, offsets, and counts are reserved for ZIP64.
    private static let zip32Limit = UInt64(UInt32.max) - 1
    private static let maximumEntries = Int(UInt16.max) - 1
    private static let chunkSize = 1024 * 1024
    private static let version: UInt16 = 20
    private static let utf8Flag: UInt16 = 1 << 11
    private static let dosDate: UInt16 = 0x0021 // January 1, 1980

    private let maximumBytes: UInt64
    private var handle: FileHandle?
    private var entries: [Entry] = []
    private var paths = [PathNode()]
    private var writtenBytes: UInt64 = 0
    private var directoryBytes: UInt64 = 0

    init(url: URL, maximumBytes: Int) throws {
        try Task.checkCancellation()
        guard let budget = UInt64(exactly: maximumBytes), budget >= Self.endSize else {
            throw Failure.archiveLimit
        }
        guard url.isFileURL else { throw CocoaError(.fileWriteInvalidFileName) }
        self.maximumBytes = min(budget, Self.zip32Limit)
        let descriptor = try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileWriteInvalidFileName) }
            let descriptor = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else { throw posixError() }
            return descriptor
        }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func asciiFilenameComponent(_ name: String) -> String {
        let folded = name.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let normalized = folded.replacingOccurrences(of: #"[^A-Za-z0-9_-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return normalized.isEmpty ? "unnamed" : String(normalized.prefix(48))
    }

    func append(path: String, data: Data, align64: Bool = false) throws {
        guard let handle else { throw Failure.closed }
        do {
            try Task.checkCancellation()
            let (name, components) = try Self.entryPath(path)
            let nameBytes = UInt64(name.count), size = UInt64(data.count)
            guard entries.count < Self.maximumEntries, size <= Self.zip32Limit else { throw Failure.archiveLimit }

            let payload = writtenBytes + Self.localHeaderSize + nameBytes
            var padding: UInt64 = align64 ? (64 - payload % 64) % 64 : 0
            if padding > 0 && padding < 4 { padding += 64 }
            let nextOffset = payload + padding + size
            let nextDirectorySize = directoryBytes + Self.directoryHeaderSize + nameBytes
            // Reserve the complete central directory and end record on every append.
            guard nextOffset + nextDirectorySize + Self.endSize <= maximumBytes else { throw Failure.archiveLimit }
            try registerPath(components)

            let entry = Entry(name: name, checksum: try Self.checksum(data), size: UInt32(size), offset: UInt32(writtenBytes))
            try Task.checkCancellation()
            try handle.write(contentsOf: Self.localHeader(for: entry, padding: Int(padding)))
            var start = data.startIndex
            while start < data.endIndex {
                try Task.checkCancellation()
                let end = data.index(start, offsetBy: min(Self.chunkSize, data.distance(from: start, to: data.endIndex)))
                try handle.write(contentsOf: data[start..<end])
                start = end
            }
            try Task.checkCancellation()
            entries.append(entry)
            writtenBytes = nextOffset
            directoryBytes = nextDirectorySize
        } catch {
            closeAfterFailure()
            throw error
        }
    }

    func finish() throws {
        guard let handle else { throw Failure.closed }
        do {
            for entry in entries {
                try Task.checkCancellation()
                try handle.write(contentsOf: Self.directoryHeader(for: entry))
            }
            try Task.checkCancellation()
            try handle.write(contentsOf: endRecord())
            guard try handle.seekToEnd() == writtenBytes + directoryBytes + Self.endSize else {
                throw Failure.sizeMismatch
            }
            try Task.checkCancellation()
            try handle.close()
            self.handle = nil
        } catch {
            closeAfterFailure()
            throw error
        }
    }

    deinit { closeAfterFailure() }

    private func closeAfterFailure() {
        try? handle?.close()
        handle = nil
    }

    private static let forbiddenPathCharacters = CharacterSet.controlCharacters
        .union(.newlines).union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
    private static let deviceNames = Set(["aux", "con", "conin$", "conout$", "nul", "prn"] +
                                         (1...9).flatMap { ["com\($0)", "lpt\($0)"] })
    private static let pathLocale = Locale(identifier: "en_US_POSIX")

    private static func entryPath(_ path: String) throws -> (Data, [String]) {
        guard !path.isEmpty, path.utf8.count <= Int(UInt16.max) else { throw Failure.invalidPath }
        let canonical = path.precomposedStringWithCanonicalMapping
        let encoded = Data(canonical.utf8)
        guard encoded.count <= Int(UInt16.max) else { throw Failure.invalidPath }
        var keys: [String] = []
        for component in canonical.split(separator: "/", omittingEmptySubsequences: false) {
            let name = String(component)
            let key = name.precomposedStringWithCompatibilityMapping
                .folding(options: .caseInsensitive, locale: pathLocale).precomposedStringWithCanonicalMapping
            guard name.utf8.count <= 255, isSafeComponent(name), isSafeComponent(key) else {
                throw Failure.invalidPath
            }
            keys.append(key)
        }
        return (encoded, keys)
    }

    private static func isSafeComponent(_ name: String) -> Bool {
        guard let last = name.last, !last.isWhitespace, last != ".",
              name.rangeOfCharacter(from: forbiddenPathCharacters) == nil else { return false }
        let stem = name.prefix { $0 != "." }.trimmingCharacters(in: .whitespacesAndNewlines)
        return !deviceNames.contains(stem.lowercased())
    }

    private func registerPath(_ components: [String]) throws {
        var node = 0
        for component in components {
            guard !paths[node].isFile else { throw Failure.conflictingPath }
            if let child = paths[node].children[component] {
                node = child
            } else {
                let child = paths.count
                paths[node].children[component] = child
                paths.append(PathNode())
                node = child
            }
        }
        guard !paths[node].isFile, paths[node].children.isEmpty else { throw Failure.conflictingPath }
        paths[node].isFile = true
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0)
        }
        return crc
    }

    private static func checksum(_ data: Data) throws -> UInt32 {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var crc = UInt32.max
            for start in stride(from: 0, to: bytes.count, by: chunkSize) {
                try Task.checkCancellation()
                let end = start + min(chunkSize, bytes.count - start)
                for byte in bytes[start..<end] {
                    crc = (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xff)]
                }
            }
            return crc ^ UInt32.max
        }
    }

    private static func localHeader(for entry: Entry, padding: Int) -> Data {
        var header = Data(capacity: Int(localHeaderSize) + entry.name.count)
        header.appendLittleEndian(UInt32(0x04034b50))
        appendEntryFields(for: entry, to: &header, padding: padding)
        header.append(entry.name)
        if padding > 0 {
            header.appendLittleEndian(UInt16(0x1986))
            header.appendLittleEndian(UInt16(padding - 4))
            header.append(Data(count: padding - 4))
        }
        return header
    }

    private static func directoryHeader(for entry: Entry) -> Data {
        var header = Data(capacity: Int(directoryHeaderSize) + entry.name.count)
        header.appendLittleEndian(UInt32(0x02014b50))
        header.appendLittleEndian(UInt16(0x0300) | version) // Unix creator.
        appendEntryFields(for: entry, to: &header)
        header.appendLittleEndian(UInt16(0)) // No entry comment.
        header.appendLittleEndian(UInt16(0)) // Starting disk.
        header.appendLittleEndian(UInt16(0)) // Internal attributes.
        header.appendLittleEndian(UInt32(0o100644) << 16) // Regular file, readable on extraction.
        header.appendLittleEndian(entry.offset)
        header.append(entry.name)
        return header
    }

    private static func appendEntryFields(for entry: Entry, to header: inout Data, padding: Int = 0) {
        header.appendLittleEndian(version)
        header.appendLittleEndian(utf8Flag)
        header.appendLittleEndian(UInt16(0)) // Stored, with no compression.
        header.appendLittleEndian(UInt16(0)) // DOS time.
        header.appendLittleEndian(dosDate)
        header.appendLittleEndian(entry.checksum)
        header.appendLittleEndian(entry.size)
        header.appendLittleEndian(entry.size)
        header.appendLittleEndian(UInt16(entry.name.count))
        header.appendLittleEndian(UInt16(padding))
    }

    private func endRecord() -> Data {
        var record = Data(capacity: Int(Self.endSize))
        record.appendLittleEndian(UInt32(0x06054b50))
        record.appendLittleEndian(UInt16(0)) // This disk.
        record.appendLittleEndian(UInt16(0)) // Central directory disk.
        record.appendLittleEndian(UInt16(entries.count))
        record.appendLittleEndian(UInt16(entries.count))
        record.appendLittleEndian(UInt32(directoryBytes))
        record.appendLittleEndian(UInt32(writtenBytes))
        record.appendLittleEndian(UInt16(0)) // No archive comment.
        return record
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var encoded = value.littleEndian
        Swift.withUnsafeBytes(of: &encoded) { append(contentsOf: $0) }
    }
}

/// Stream rendered files to a private staging archive. Only one encoded frame
/// needs to live in memory and a failed shot never replaces the previous set.
public enum StudioArchive {
    public static func write(to destination: URL, replacingExisting: Bool, files: [String],
                             validate: @escaping @Sendable () throws -> Void,
                             data: @escaping @Sendable (Int) async throws -> Data) async throws {
        try await STEPDestination.write(to: destination, replacingExisting: replacingExisting,
                                        beforeReplacement: validate) { staging in
            let writer = try StoredZIPWriter(url: staging, maximumBytes: 512 * 1024 * 1024)
            for (index, name) in files.enumerated() {
                try Task.checkCancellation()
                try validate()
                try writer.append(path: name, data: await data(index))
            }
            try writer.finish()
        }
    }
}

/// USDZ requires an uncompressed root layer first and aligned file contents.
public enum USDZArchive {
    public static func write(to url: URL, layer: Data, texture: Data?) throws {
        let writer = try StoredZIPWriter(url: url, maximumBytes: 512 * 1024 * 1024)
        try writer.append(path: "Assembly.usda", data: layer, align64: true)
        if let texture { try writer.append(path: "Decal.png", data: texture, align64: true) }
        try writer.finish()
    }
}

/// Writes a new, unpublished staging file. The caller owns revision checks and replacement.
public enum STEPArchive {
    public static func write(to file: URL, parts: [(name: String, bytes: Data)], manifest: Data) throws {
        let archive = try StoredZIPWriter(url: file, maximumBytes: 512 * 1024 * 1024)
        for part in parts { try archive.append(path: part.name, data: part.bytes) }
        try archive.append(path: "manifest.json", data: manifest)
        try archive.finish()
    }
}
