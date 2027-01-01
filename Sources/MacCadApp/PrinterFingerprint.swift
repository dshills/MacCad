import CryptoKit
import Foundation
import MacCadPersistence

/// MOD-173. Keep all six measurements from a print together. A measured hole
/// can track the outside diameter or move against it from one run to the next.
struct PrinterFingerprint: Codable, Equatable, Sendable {
    struct Reading: Codable, Equatable, Sendable {
        /// Signed whole-width errors remaining after removing X scale.
        let outsideMM, holeMM: Double
        /// Extra first-layer material on *one* side.
        let footMM: Double
        /// Signed scale error in printer axes. Negative means shrinkage.
        let xPercent, yPercent, zPercent: Double

        func validate() throws {
            guard (-10...10).contains(outsideMM), (-10...10).contains(holeMM),
                  (0...5).contains(footMM), [xPercent,yPercent,zPercent].allSatisfy({ (-20...20).contains($0) }) else {
                throw MCPFailure("Use outside and hole errors within ±10 mm, spread of 0–5 mm per side and axis changes within ±20%.")
            }
        }
    }

    struct Feedback: Codable, Equatable, Sendable {
        static let kinds = ["sliding", "rotating", "snap", "thread", "gear", "hinge"]
        let kind: String
        /// Per-side clearance. A negative measurement records interference.
        let nominalGapMM, measuredGapMM: Double
        let passed: Bool
        var context: String? = nil

        func validate() throws {
            guard Self.kinds.contains(kind), (0...10).contains(nominalGapMM),
                  (-10...10).contains(measuredGapMM) else {
                throw MCPFailure("Choose a known fit, a nominal gap of 0–10 mm and a measured gap within ±10 mm per side.")
            }
            if let context {
                guard (1...120).contains(context.count), context.utf8.count <= 1024,
                      !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      context.rangeOfCharacter(from: .controlCharacters) == nil else {
                    throw MCPFailure("Use a fit description of 1–120 characters on one line.")
                }
            }
        }
    }

    struct Stats: Codable, Equatable, Sendable {
        let mean, median, mad, min, max: Double
        /// A single observation does not establish a sample deviation.
        let sigma: Double?

        init?(_ values: [Double]) {
            guard !values.isEmpty else { return nil }
            func middle(_ sorted: [Double]) -> Double {
                (sorted[(sorted.count-1)/2] + sorted[sorted.count/2]) / 2
            }
            let ordered = values.sorted()
            let center = middle(ordered), average = ordered.reduce(0,+) / Double(ordered.count)
            min = ordered[0]
            max = ordered[ordered.count-1]
            mean = average
            median = center
            mad = middle(ordered.map { abs($0 - center) }.sorted())
            sigma = ordered.count > 1 ? sqrt(ordered.reduce(0.0) { sum, value in
                sum + (value - average) * (value - average)
            } / Double(ordered.count - 1)) : nil
        }
    }

    struct Summary: Codable, Equatable, Sendable {
        let count: Int
        let outsideMM, holeMM, footMM, xPercent, yPercent, zPercent: Stats?
        let feedbackCount, passed: Int
    }

    private struct Setup: Equatable, Codable, Sendable {
        let printer, material: String
        let nozzle, layer: Double
        let orientation: PrintStudio.Orientation

        func validate() throws {
            guard orientation != .automatic, orientation != .compact else {
                throw MCPFailure("Use the actual print orientation for each fingerprint.")
            }
            var profile = PrinterProfile(printer, 200, 200, 200)
            profile.material = material
            profile.nozzle = nozzle
            profile.layer = layer
            try profile.validate()
        }
    }

    private let setup: Setup
    private(set) var readings: [Reading] = []
    private(set) var feedback: [Feedback] = []
    var orientation: PrintStudio.Orientation { setup.orientation }
    var summary: Summary {
        Summary(count: readings.count, outsideMM: Stats(readings.map(\.outsideMM)),
                holeMM: Stats(readings.map(\.holeMM)), footMM: Stats(readings.map(\.footMM)),
                xPercent: Stats(readings.map(\.xPercent)), yPercent: Stats(readings.map(\.yPercent)),
                zPercent: Stats(readings.map(\.zPercent)), feedbackCount: feedback.count,
                passed: feedback.filter(\.passed).count)
    }

    init(profile: PrinterProfile, orientation: PrintStudio.Orientation) {
        setup = Setup(printer: profile.name.precomposedStringWithCanonicalMapping,
                      material: profile.material.precomposedStringWithCanonicalMapping,
                      nozzle: profile.nozzle, layer: profile.layer, orientation: orientation)
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        setup = try fields.decode(Setup.self, forKey: .setup)
        readings = try fields.decode([Reading].self, forKey: .readings)
        feedback = try fields.decode([Feedback].self, forKey: .feedback)
        try validate()
    }

    private func validate() throws {
        try setup.validate()
        guard readings.count <= 10_000, feedback.count <= 10_000 else {
            throw MCPFailure("Use at most 10,000 measurements and 10,000 fit results per setup.")
        }
        for r in readings { try r.validate() }
        for f in feedback { try f.validate() }
    }

    /// Use independent reference spans (e.g. center distances) for the axis
    /// scales. Both outside and hole diameters are measured along printer X.
    static func calibrated(nominalOutside: Double, measuredOutside: Double,
                           nominalHole: Double, measuredHole: Double, footMM: Double,
                           nominalAxes: SIMD3<Double>, measuredAxes: SIMD3<Double>) throws -> Reading {
        let spans = [nominalOutside, measuredOutside, nominalHole, measuredHole,
                     nominalAxes.x, nominalAxes.y, nominalAxes.z, measuredAxes.x, measuredAxes.y, measuredAxes.z]
        guard spans.allSatisfy({ $0 > 0 && $0 <= 10_000 }) else {
            throw MCPFailure("Enter positive reference and measured spans up to 10,000 mm.")
        }
        let ratios = measuredAxes / nominalAxes
        let reading = Reading(outsideMM: measuredOutside - nominalOutside * ratios.x,
                              holeMM: measuredHole - nominalHole * ratios.x, footMM: footMM,
                              xPercent: (ratios.x - 1) * 100, yPercent: (ratios.y - 1) * 100,
                              zPercent: (ratios.z - 1) * 100)
        try reading.validate()
        return reading
    }

    static let csvHeader = "outsideMM,holeMM,footMM,xPercent,yPercent,zPercent"

    static func readings(csv: String) throws -> [Reading] {
        let table = try ProductionMeasurements(csv: csv)
        let names = csvHeader.components(separatedBy: ",")
        guard table.columns.count == names.count else { throw MCPFailure("Use these six columns: \(csvHeader).") }
        let columns = try names.map { try table.columnIndex($0) }
        return try table.rows.enumerated().map { i, row in
            let v = columns.map { row[$0] }
            let reading = Reading(outsideMM: v[0], holeMM: v[1], footMM: v[2],
                                  xPercent: v[3], yPercent: v[4], zPercent: v[5])
            do { try reading.validate() }
            catch { throw MCPFailure("Line \(i + 2). \(error.localizedDescription)") }
            return reading
        }
    }

    // One local file per physical setup. Documents contain no paths or printer history.
    private static let fileLimit = 4 * 1024 * 1024
    private func location(in root: URL?) throws -> URL {
        try setup.validate()
        var directory = root
        #if DEBUG
        if directory == nil, let scratch = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"], !scratch.isEmpty {
            directory = URL(fileURLWithPath: scratch, isDirectory: true)
        }
        #endif
        guard let folder = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { throw MCPFailure("Cannot locate the printer fingerprint library.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let key = SHA256.hash(data: try encoder.encode(setup)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("MacCad/Printer Fingerprints-v1/\(key).json")
    }

    private static func read(_ url: URL) throws -> Self? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: fileLimit + 1), data.count <= fileLimit else {
            throw MCPFailure("The printer fingerprint is empty or over 4 MiB.")
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    @MainActor static func load(profile: PrinterProfile, orientation: PrintStudio.Orientation, root: URL? = nil) throws -> Self {
        let empty = Self(profile: profile, orientation: orientation)
        guard let saved = try read(empty.location(in: root)) else { return empty }
        guard saved.setup == empty.setup else { throw MCPFailure("Saved fingerprint belongs to a different printer setup.") }
        return saved
    }

    @MainActor mutating func append(readings: [Reading] = [], feedback: [Feedback] = [], root: URL? = nil) throws {
        guard !readings.isEmpty || !feedback.isEmpty else { throw MCPFailure("Provide measurements or a fit result.") }
        var updated = self
        updated.readings += readings
        updated.feedback += feedback
        try updated.validate()
        try persist(updated, root: root)
        self = updated
    }

    @MainActor mutating func clear(root: URL? = nil) throws {
        try persist(nil, root: root)
        readings.removeAll()
        feedback.removeAll()
    }

    // A headless agent may run alongside an editor. Refuse a stale write or
    // clear instead of losing measurements recorded by the other process.
    @MainActor private func persist(_ proposed: Self?, root: URL?) throws {
        let file = try location(in: root)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?, writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: file, options: proposed == nil ? .forDeleting : .forReplacing,
                                       error: &coordinationError) { url in
            do {
                let current = try Self.read(url)
                guard current == self || (current == nil && readings.isEmpty && feedback.isEmpty) else {
                    throw MCPFailure("Printer fingerprint changed in another window. Reload it before saving.")
                }
                if let proposed {
                    let data = try JSONEncoder().encode(proposed)
                    guard data.count <= Self.fileLimit else { throw MCPFailure("Printer fingerprint would exceed 4 MiB.") }
                    try data.write(to: url, options: .atomic)
                } else if current != nil {
                    try FileManager.default.removeItem(at: url)
                }
            } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }
}
