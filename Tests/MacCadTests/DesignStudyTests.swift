import Foundation
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class DesignStudyTests: XCTestCase {
    @MainActor func testBriefPagesAreRevisionBoundAndMetricsIncludeEveryMatch() async throws {
        let h = makeHistory()
        let service = geometry
        _ = try await addImportedBody(service.box(width: 2, depth: 3, height: 4), name: "Bearing 1", to: h)
        let (second, _) = try await addImportedBody(service.box(width: 4, depth: 3, height: 4), name: "Bearing 2", to: h)
        try await edit(h) { package in
            package.manifest.bodies[1].visible = false
            package.manifest.bodies[0].densityKgM3 = 7800
        }
        let part = h.current
        func brief(_ values: MacCadMCP.Object) throws -> MacCadMCP.Object {
            try MacCadMCP.designBrief(.init(values: values), part: part)
        }
        let result = try brief(["query": "bEAR", "order": "largest", "limit": 1])
        XCTAssertEqual(result["matches"] as? Int, 2)
        XCTAssertEqual(result["nextOffset"] as? Int, 1)
        let page = try XCTUnwrap(result["items"] as? [MacCadMCP.Object])
        XCTAssertEqual(page.first?["id"] as? String, second.bodyId.description)
        let totals = try XCTUnwrap(result["scope"] as? MacCadMCP.Object)
        XCTAssertEqual(try XCTUnwrap(totals["volumeMM3"] as? Double), 72, accuracy: 1e-8)
        XCTAssertNil(totals["massGrams"])
        let visible = try XCTUnwrap(brief(["visibleOnly": true])["scope"] as? MacCadMCP.Object)
        XCTAssertEqual(try XCTUnwrap(visible["massGrams"] as? Double), 0.1872, accuracy: 1e-8)
        XCTAssertThrowsError(try brief(["offset": 1]))
        XCTAssertThrowsError(try brief(["offset": 1, "revision": part.package.manifest.revision + 1]))
        XCTAssertNil(try brief(["offset": 1, "revision": part.package.manifest.revision])["nextOffset"])
        XCTAssertNil(try brief(["query": "No such part"])["scope"])
        XCTAssertEqual(h.current.evaluationID, part.evaluationID)
    }
}
