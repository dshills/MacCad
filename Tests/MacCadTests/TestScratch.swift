import Foundation
import XCTest

final class TestScratch: NSObject, XCTestObservation, @unchecked Sendable {
    private static let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let root = project.appendingPathComponent(".build/test-scratch", isDirectory: true)

    private static let shared: TestScratch = {
        let scratch = TestScratch()
        XCTestObservationCenter.shared.addTestObserver(scratch)
        return scratch
    }()

    private struct Lease {
        let directory: URL
        let runner: Process
        let keepAlive: FileHandle

        init() throws {
            runner = Process()
            let input = Pipe()
            let output = Pipe()
            keepAlive = input.fileHandleForWriting
            runner.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            runner.arguments = [TestScratch.project.appendingPathComponent("Scripts/with-maccad-scratch.py").path,
                                "--hold-open"]
            runner.standardInput = input
            runner.standardOutput = output

            try runner.run()
            do {
                guard let data = try output.fileHandleForReading.readToEnd(),
                      let path = String(data: data, encoding: .utf8), !path.isEmpty else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: TestScratch.root.path])
                }
                directory = URL(fileURLWithPath: path, isDirectory: true)
            } catch {
                try? keepAlive.close()
                runner.waitUntilExit()
                throw error
            }
        }

        func close() {
            try? keepAlive.close()
            runner.waitUntilExit()
        }
    }

    private let lock = NSLock()
    private var lease: Lease?

    static var directory: URL {
        get throws {
            // The CLI holds its own lease. XCTest can reset the host app's TMPDIR.
            if let path = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"], !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return try shared.localDirectory()
        }
    }

    private func localDirectory() throws -> URL {
        try lock.withLock {
            if let lease { return lease.directory }
            let created = try Lease()
            lease = created
            return created.directory
        }
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        lock.withLock {
            lease?.close()
            lease = nil
        }
    }
}
