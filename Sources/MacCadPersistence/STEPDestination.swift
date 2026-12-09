import Darwin
import Foundation

public enum STEPDestination {
    private struct DestinationVersion: Equatable {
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

    struct DestinationChanged: LocalizedError {
        var errorDescription: String? { "The export destination changed while the file was being prepared. Choose a destination again." }
    }

    public static func write(to destination: URL, afterReplacement: (@Sendable () async -> Void)? = nil,
                             using writer: @Sendable (URL) async throws -> Void) async throws {
        let expected = try destination.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileWriteInvalidFileName) }
            return try destinationVersion(at: path)
        }
        let files = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(
            ".maccad-" + UUID().uuidString, isDirectory: true
        )
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        let stagedFile = staging.appendingPathComponent(destination.lastPathComponent)
        try await writer(stagedFile)
        try Task.checkCancellation()
        try replace(destination, with: stagedFile, expecting: expected)
        if let afterReplacement { await afterReplacement() }
    }

    private static func destinationVersion(at path: UnsafePointer<CChar>) throws -> DestinationVersion? {
        var metadata = stat()
        guard lstat(path, &metadata) == 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return DestinationVersion(metadata)
    }

    private static func replace(_ destination: URL, with stagedFile: URL, expecting expected: DestinationVersion?) throws {
        var coordinationError: NSError?
        var replacementError: Error?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinationError) { url in
            do {
                try Task.checkCancellation()
                try stagedFile.withUnsafeFileSystemRepresentation { source in
                    try url.withUnsafeFileSystemRepresentation { target in
                        guard let source, let target else { throw CocoaError(.fileWriteInvalidFileName) }
                        guard try destinationVersion(at: target) == expected else { throw DestinationChanged() }
                        // An absent destination must stay absent through installation,
                        // even for callers that do not participate in file coordination.
                        let code = expected == nil
                            ? renameatx_np(AT_FDCWD, source, AT_FDCWD, target, UInt32(RENAME_EXCL))
                            : rename(source, target)
                        guard code == 0 else {
                            if expected == nil, errno == EEXIST { throw DestinationChanged() }
                            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                        }
                    }
                }
            } catch {
                replacementError = error
            }
        }
        if let error = replacementError ?? coordinationError { throw error }
    }
}
