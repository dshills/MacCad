import MacCadPersistence
import XCTest
@testable import MacCad

// MOD-173. All disk writes use an isolated test library.
final class PrinterFingerprintTests: XCTestCase {
    typealias Fingerprint = PrinterFingerprint

    func testCaliperReadingsRemoveAxisShrinkOnceAndPreserveSideUnits() throws {
        let result = try Fingerprint.calibrated(nominalOutside: 20, measuredOutside: 19.85,
            nominalHole: 10, measuredHole: 9.75, footMM: 0.08,
            nominalAxes: [50,40,20], measuredAxes: [49.5,40.2,19.9])
        XCTAssertEqual(result.outsideMM, 0.05, accuracy: 1e-12)
        XCTAssertEqual(result.holeMM, -0.15, accuracy: 1e-12)
        XCTAssertEqual(result.footMM, 0.08)
        XCTAssertEqual(result.xPercent, -1, accuracy: 1e-12)
        XCTAssertEqual(result.yPercent, 0.5, accuracy: 1e-12)
        XCTAssertEqual(result.zPercent, -0.5, accuracy: 1e-12)
        XCTAssertThrowsError(try Fingerprint.calibrated(nominalOutside: 20, measuredOutside: 20,
            nominalHole: 10, measuredHole: 10, footMM: 0.1, nominalAxes: [50,40,0], measuredAxes: [50,40,20]))
    }

    @MainActor func testPairedCSVPreservesOutliersAndReportsRobustSpread() throws {
        let inputs = try Fingerprint.readings(csv: """
        zPercent,holeMM,footMM,Xpercent,yPercent,outsideMM
        0,-0.02,0.1,-1,0,0.01
        0,-0.03,0.1,-2,0,0.02
        0,-0.04,0.1,-3,0,0.03
        0,-0.05,0.1,-4,0,0.90
        """)
        XCTAssertEqual(inputs.map(\.outsideMM), [0.01,0.02,0.03,0.90])
        XCTAssertEqual(inputs.map(\.xPercent), [-1,-2,-3,-4])
        let root = try temporaryFolder()
        var record = Fingerprint(profile: PrinterProfile.presets[0], orientation: .right)
        XCTAssertNil(record.summary.outsideMM)
        try record.append(readings: [inputs[0]], root: root)
        XCTAssertNil(try XCTUnwrap(record.summary.outsideMM).sigma)
        try record.append(readings: Array(inputs.dropFirst()), root: root)
        let stats = try XCTUnwrap(record.summary.outsideMM)
        XCTAssertEqual(stats.mean, 0.24, accuracy: 1e-12)
        XCTAssertEqual(stats.median, 0.025, accuracy: 1e-12)
        XCTAssertEqual(stats.mad, 0.01, accuracy: 1e-12)
        XCTAssertEqual(stats.max, 0.9)
        XCTAssertEqual(try XCTUnwrap(record.summary.xPercent?.sigma), sqrt(5.0/3.0), accuracy: 1e-12)
        XCTAssertEqual(try jsonRoundTrip(record), record)
        let header = Fingerprint.csvHeader
        for csv in [header + "\n0,0,0,0,0,0\n0,0,-1,0,0,0", header + "\n0,0,0,0,0,0\n0,0,0,0,0,21",
                    "outsideMM,holeMM,footMM,xPercent,yPercent,unknown\n0,0,0,0,0,0\n0,0,0,0,0,0"] {
            XCTAssertThrowsError(try Fingerprint.readings(csv: csv))
        }
    }

    @MainActor func testPrinterFilamentNozzleLayerAndPoseScopeFeedbackAndRejectStaleEdits() throws {
        let root = try temporaryFolder(), p = PrinterProfile.presets[0]
        @MainActor func load(_ profile: PrinterProfile, _ orientation: PrintStudio.Orientation) throws -> Fingerprint {
            try Fingerprint.load(profile: profile, orientation: orientation, root: root)
        }
        let fail = Fingerprint.Feedback(kind: "hinge", nominalGapMM: 0.1, measuredGapMM: -0.02,
                                        passed: false, context: "Scatto • carrier")
        let pass = Fingerprint.Feedback(kind: "hinge", nominalGapMM: 0.25, measuredGapMM: 0.1, passed: true)
        var original = try load(p, .front)
        try original.append(feedback: [fail], root: root)
        var latest = try load(p, .front)
        try latest.append(feedback: [pass], root: root)
        XCTAssertEqual(latest.summary.feedbackCount, 2)
        XCTAssertEqual(latest.summary.passed, 1)
        XCTAssertThrowsError(try original.clear(root: root))
        XCTAssertThrowsError(try original.append(feedback: [fail], root: root))
        XCTAssertEqual(original.feedback, [fail])
        var invalid = pass
        invalid.context = String(repeating: "x", count: 121)
        XCTAssertThrowsError(try latest.append(feedback: [pass, invalid], root: root))
        XCTAssertEqual(try load(p, .front).feedback, [fail, pass])
        XCTAssertEqual(latest.feedback, [fail, pass])
        let edits: [(inout PrinterProfile) -> Void] = [
            { $0.name += " B" }, { $0.material = "PETG" }, { $0.nozzle = 0.6 }, { $0.layer = 0.15 }
        ]
        for edit in edits {
            var other = p
            edit(&other)
            XCTAssertTrue(try load(other, .front).feedback.isEmpty)
        }
        XCTAssertThrowsError(try load(p, .automatic))
        XCTAssertThrowsError(try load(p, .compact))
        var second = try load(p, .back)
        XCTAssertTrue(second.feedback.isEmpty)
        try second.append(feedback: [pass], root: root)
        try latest.clear(root: root)
        XCTAssertTrue(try load(p, .front).feedback.isEmpty)
        XCTAssertEqual(try load(p, .back), second)
    }
}
