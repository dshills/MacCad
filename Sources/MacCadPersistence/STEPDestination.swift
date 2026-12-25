import Darwin
import Foundation
import MacCadCore

public enum STEPDestination {
    struct DestinationChanged: LocalizedError {
        var errorDescription: String? { "The export destination changed while the file was being prepared. Choose a destination again." }
    }

    public static func write(to destination: URL, replacingExisting: Bool = true,
                             beforeReplacement: (@Sendable () throws -> Void)? = nil,
                             afterReplacement: (@Sendable () async -> Void)? = nil,
                             using writer: @Sendable (URL) async throws -> Void) async throws {
        let expected = try destination.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileWriteInvalidFileName) }
            return try FileVersion.atPath(path)
        }
        if !replacingExisting, expected != nil { throw CocoaError(.fileWriteFileExists) }
        let staging = try makeStagingDirectory(beside: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        let stagedFile = staging.appendingPathComponent(destination.lastPathComponent)
        try await writer(stagedFile)
        let access = STEPFileAccess()
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try access.perform { coordinator in
                    try replace(destination, with: stagedFile, expecting: expected, using: coordinator,
                                beforeReplacement: beforeReplacement)
                }
            } onCancel: { access.cancel() }
        } catch let error as CocoaError where error.code == .userCancelled {
            throw CancellationError()
        }
        if let afterReplacement { await afterReplacement() }
    }

    private static func replace(_ destination: URL, with stagedFile: URL, expecting expected: FileVersion?,
                                using coordinator: NSFileCoordinator,
                                beforeReplacement: (@Sendable () throws -> Void)?) throws {
        try coordinate(destination, writing: true, using: coordinator) { url in
            try stagedFile.withUnsafeFileSystemRepresentation { source in
                try url.withUnsafeFileSystemRepresentation { target in
                    guard let source, let target else { throw CocoaError(.fileWriteInvalidFileName) }
                    func validateInstallation() throws {
                        guard try FileVersion.atPath(target) == expected else { throw DestinationChanged() }
                        try Task.checkCancellation()
                    }
                    try validateInstallation()
                    if let beforeReplacement {
                        try beforeReplacement()
                        // Validation can outlast the earlier destination and cancellation checks.
                        try validateInstallation()
                    }
                    // An absent destination must stay absent through installation,
                    // even for callers that do not participate in file coordination.
                    if expected == nil {
                        let code = installExclusively(source, at: target)
                        if code == EEXIST { throw DestinationChanged() }
                        guard code == 0 else { throw posixError(code) }
                    } else {
                        guard rename(source, target) == 0 else { throw posixError() }
                    }
                }
            }
        }
    }
}
