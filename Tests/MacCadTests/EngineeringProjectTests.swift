import XCTest
import MacCadSketch
import MacCadPersistence
@testable import MacCadCore
@testable import MacCad

final class EngineeringProjectTests: XCTestCase {
    @MainActor func testAllHistoriesValidateBeforeFirstCommit() async throws {
        let a = makeHistory(), b = makeHistory()
        func set(_ history: PartHistory, _ text: String) async throws -> PartHistory.Candidate {
            var package = history.current.package
            package.manifest.setParameters([.init(name: "pitch", kind: .length, formula: try .init(text, unit: .mm))])
            return try await history.prepareParameterEdit(package)
        }
        let ca = try await set(a, "2 mm"), cb = try await set(b, "2 mm")
        let target = try a.projectResult(ca)
        XCTAssertEqual(target.package.manifest.revision, a.current.package.manifest.revision + 1)
        XCTAssertThrowsError(try PartHistory.commitProject([(a, ca),(a, ca)]))
        try b.commit(cb)
        XCTAssertThrowsError(try PartHistory.commitProject([(a, ca),(b, cb)]))
        XCTAssertFalse(a.canUndo)
        let fresh = try await set(b,"3 mm")
        try PartHistory.commitProject([(a, ca),(b, fresh)])
        XCTAssertEqual(a.current.package.manifest, target.package.manifest)
        XCTAssertEqual(try b.current.package.manifest.parameterValues()["pitch"]?.value, 3)
        XCTAssertThrowsError(try PartHistory.commitProject([(a,ca)]))
    }
}
