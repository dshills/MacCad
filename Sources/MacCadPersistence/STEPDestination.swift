import Darwin
import Foundation

public enum STEPDestination {
    public static func write(to destination: URL, using writer: @Sendable (URL) async throws -> Void) async throws {
        let files = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(
            ".maccad-" + UUID().uuidString, isDirectory: true
        )
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        let stagedFile = staging.appendingPathComponent(destination.lastPathComponent)
        try await writer(stagedFile)
        try Task.checkCancellation()
        try replace(destination, with: stagedFile)
    }

    private static func replace(_ destination: URL, with stagedFile: URL) throws {
        var coordinationError: NSError?
        var replacementError: Error?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinationError) { url in
            do {
                try Task.checkCancellation()
                try stagedFile.withUnsafeFileSystemRepresentation { source in
                    try url.withUnsafeFileSystemRepresentation { target in
                        guard let source, let target else { throw CocoaError(.fileWriteInvalidFileName) }
                        guard rename(source, target) == 0 else {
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
