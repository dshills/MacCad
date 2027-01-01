import XCTest
@testable import MacCad

// MOD-172, SCOPE-03. Preserve real paired observations across UI and MCP.
final class ProductionMeasurementsTests: XCTestCase {
    func testPairedDeviationsPreserveBiasOutliersAndDuplicateRows() throws {
        let csv = "\u{feff}\"Spacer, A\",\"Race \"\"B\"\"\"\r\n"
            + "0.001,3e-3\r\n0.001,0.003\r\n\"0.001\",0.003\r\n+0.013,-0.009\r\n"
        let m = try ProductionMeasurements(csv: csv)
        XCTAssertEqual(m.columns, ["Spacer, A", "Race \"B\""])
        XCTAssertEqual(try m.columnIndex("  SPACER, a "), 0)
        XCTAssertThrowsError(try m.columnIndex("Spacer"))
        let first = m.summaries[0]
        XCTAssertEqual(first.meanMM, 0.004, accuracy: 1e-12)
        XCTAssertEqual(first.sampleSigmaMM, 0.006, accuracy: 1e-12)
        XCTAssertEqual(first.minimumMM, 0.001)
        XCTAssertEqual(first.medianMM, 0.001)
        XCTAssertEqual(first.maximumMM, 0.013)
        XCTAssertEqual(m.row(atUnit: 0), [0.001, 0.003])
        XCTAssertEqual(m.row(atUnit: 0.75.nextDown), [0.001, 0.003])
        XCTAssertEqual(m.row(atUnit: 0.75), [0.013, -0.009])
        XCTAssertEqual(m.row(atUnit: 1), [0.013, -0.009])
        XCTAssertEqual(try ProductionMeasurements(csv: m.csv), m)
        XCTAssertEqual(try JSONDecoder().decode(ProductionMeasurements.self, from: JSONEncoder().encode(m)), m)
    }

    func testInvalidReadingsFailAtomicallyIncludingOnDecode() throws {
        for csv in ["", "head\n0", "A,a\n0,1\n2,3", "A,\n0,1\n2,3", "A,B\n0,1\n2", "A\n0\n\n1",
                    "A\n1\nNaN", "A\n0\n-inf", "A\n1\n100001", "A\n0\n0x1p2", "A\n0\n1 mm",
                    "A\n1\n\"2", "A\n1\n\"2\"3", "A\n2\n2\u{0}1", "A,B\n1,2\n3,"] {
            XCTAssertThrowsError(try ProductionMeasurements(csv: csv), csv)
            let data = try JSONEncoder().encode(csv)
            XCTAssertThrowsError(try JSONDecoder().decode(ProductionMeasurements.self, from: data), csv)
        }
    }

    func testObservationLimitsAndFileImport() throws {
        let url = try temporaryFolder().appendingPathComponent("spacer.csv")
        try Data("race\n-0.002\n0.004".utf8).write(to: url)
        XCTAssertEqual(try ProductionMeasurements(contentsOf: url).summaries[0].medianMM, 0.001, accuracy: 1e-12)
        try Data([0xff,0x00]).write(to: url)
        XCTAssertThrowsError(try ProductionMeasurements(contentsOf: url))
        try Data(repeating: 32, count: ProductionMeasurements.byteLimit + 1).write(to: url)
        XCTAssertThrowsError(try ProductionMeasurements(contentsOf: url))
        let readings = "race" + String(repeating: "\n0", count: 10_000)
        XCTAssertEqual(try ProductionMeasurements(csv: readings).rows.count, 10_000)
        XCTAssertThrowsError(try ProductionMeasurements(csv: readings + "\n0"))
        let header = (1...11).map { "c\($0)" }.joined(separator: ",")
        let record = "\n0" + String(repeating: ",0", count: 10)
        XCTAssertThrowsError(try ProductionMeasurements(csv: header + String(repeating: record, count: 10_000)))
    }
}
