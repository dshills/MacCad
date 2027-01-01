import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// MOD-172. Signed deviations from nominal in mm. Each row is a real build.
/// Draw the whole row together so shared tooling effects and skew survive resampling.
struct ProductionMeasurements: Codable, Equatable, Sendable {
    struct Summary: Codable, Equatable, Sendable {
        let name: String
        let meanMM, sampleSigmaMM, minimumMM, medianMM, maximumMM: Double
    }

    private struct Issue: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static let byteLimit = 2 * 1024 * 1024
    let columns: [String]
    let rows: [[Double]]
    let summaries: [Summary]

    init(contentsOf url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: Self.byteLimit + 1),
              let text = String(data: data, encoding: .utf8) else {
            throw Issue("Choose a UTF-8 CSV of signed deviations in mm.")
        }
        try self.init(csv: text)
    }

    init(csv: String) throws {
        guard csv.utf8.count <= Self.byteLimit else { throw Issue("Use a CSV no larger than 2 MiB.") }
        let text = csv.first == "\u{feff}" ? csv.dropFirst() : csv[...]
        let lines = text.split(maxSplits: 10_002, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first else { throw Issue("Give each measurement column a name.") }
        let names = try Self.fields(first, lineNumber: 1)
        var seen = Set<String>()
        for name in names {
            guard !name.isEmpty, name.utf8.count <= 128, name.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw Issue("Use column names of 1–128 bytes without control characters.")
            }
            guard seen.insert(name.lowercased()).inserted else { throw Issue("Duplicate column “\(name)”. Use distinct names.") }
        }
        // A final line ending is optional. Never drop incomplete or blank observations.
        let records = lines.dropFirst().dropLast(lines.last?.isEmpty == true ? 1 : 0)
        guard (2...10_000).contains(records.count), records.count * names.count <= 100_000 else {
            throw Issue("Use 2–10,000 readings per column and at most 100,000 values in total.")
        }
        var samples = [[Double]]()
        samples.reserveCapacity(records.count)
        for (index, record) in records.enumerated() {
            let line = index + 2
            let fields = try Self.fields(record, lineNumber: line)
            guard fields.count == names.count else {
                throw Issue("Line \(line) needs \(names.count) values, one per column.")
            }
            samples.append(try fields.enumerated().map { i, field in
                guard field.utf8.count <= 64, field.utf8.allSatisfy({ "0123456789+-.Ee".utf8.contains($0) }),
                      let value = Double(field), abs(value) <= 100_000 else {
                    throw Issue("Line \(line), “\(names[i])” needs a signed deviation in mm. Use a decimal point.")
                }
                return value
            })
        }
        columns = names
        rows = samples
        summaries = names.indices.map { i in
            let values = samples.map { $0[i] }.sorted()
            let n = values.count
            let mean = values.reduce(0, +) / Double(n)
            let variance = values.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n - 1)
            return Summary(name: names[i], meanMM: mean, sampleSigmaMM: sqrt(variance),
                           minimumMM: values[0], medianMM: (values[(n - 1) / 2] + values[n / 2]) / 2, maximumMM: values[n - 1])
        }
        guard self.csv.utf8.count <= Self.byteLimit else { throw Issue("Export fewer readings to keep the saved CSV under 2 MiB.") }
    }

    private static func fields(_ line: Substring, lineNumber: Int) throws -> [String] {
        var fields = [String]()
        var value = "", quoted = false, closed = false
        for ch in line {
            if ch == "," && !quoted {
                fields.append(value.trimmingCharacters(in: .whitespaces))
                guard fields.count < 64 else { throw Issue("Use at most 64 CSV columns.") }
                value = ""
                closed = false
            } else if ch == "\"" {
                if quoted { quoted = false; closed = true }
                else if closed { value.append(ch); closed = false; quoted = true }
                else if value.isEmpty { quoted = true }
                else { throw Issue("Unexpected quote on line \(lineNumber).") }
            } else if closed {
                throw Issue("Expected a comma after the quoted field on line \(lineNumber).")
            } else {
                value.append(ch)
            }
        }
        guard !quoted else { throw Issue("Unclosed quoted field on line \(lineNumber). Keep each reading on one line.") }
        fields.append(value.trimmingCharacters(in: .whitespaces))
        return fields
    }

    var csv: String {
        let header = columns.map { name in
            name.contains(",") || name.contains("\"") ? "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : name
        }.joined(separator: ",")
        return header + "\n" + rows.map { row in row.map { String($0) }.joined(separator: ",") }.joined(separator: "\n")
    }

    // Persistence and MCP both re-enter the same validation path. Never trust a stored summary.
    init(from decoder: Decoder) throws { try self.init(csv: decoder.singleValueContainer().decode(String.self)) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(csv)
    }

    func columnIndex(_ name: String) throws -> Int {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard let i = columns.firstIndex(where: { $0.lowercased() == key }) else {
            throw Issue("No measurement column named “\(name)”. Check the CSV header.")
        }
        return i
    }

    func row(atUnit u: Double) -> [Double] {
        let unit = min(1, max(0, u.isFinite ? u : 0))
        return rows[min(rows.count - 1, Int(unit * Double(rows.count)))]
    }
}

struct ProductionMeasurementsView: View {
    @Binding var measurements: ProductionMeasurements?
    @State private var importing = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button { importing = true } label: {
                    Label(measurements == nil ? "Import CSV…" : "Replace CSV…", systemImage: "square.and.arrow.down")
                }
                if measurements != nil {
                    Button("Clear") { measurements = nil; failure = nil }
                }
            }
            if let failure { Text(failure).foregroundStyle(.red).font(.caption) }
            if let m = measurements {
                DisclosureGroup("\(m.rows.count) paired readings · mm") {
                    ForEach(m.summaries, id: \.name) { column in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: column.name).fontWeight(.medium)
                            Text(String(format: "Mean %+.5g    ·    σ %.5g", column.meanMM, column.sampleSigmaMM))
                            Text(String(format: "%+.5g … %+.5g    ·    Median %+.5g", column.minimumMM, column.maximumMM, column.medianMM))
                        }.font(.caption).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Text("Each simulated build reuses one whole row. Unseen extremes may be missing.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Name each column. Enter signed deviations from nominal in mm, one build per row.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                measurements = try ProductionMeasurements(contentsOf: url)
                failure = nil
            } catch { failure = error.localizedDescription }
        }
    }
}
